// SPDX-License-Identifier: MIT
package memory

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
	_ "modernc.org/sqlite"
)

const memoryIndexSchemaVersion = "2"

// Store is a pure-Go SQLite (WAL + FTS5 + CJK bigrams) derived index and Staging Inbox store.
type Store struct {
	mu     sync.Mutex
	db     *sql.DB
	dbPath string
}

// OpenStore opens or creates <dbPath> with WAL, FTS5, and forward-compatible migrations.
func OpenStore(dbPath string) (*Store, error) {
	if strings.TrimSpace(dbPath) == "" {
		return nil, errors.New("empty memory dbPath")
	}
	if dbPath != ":memory:" && !strings.HasPrefix(dbPath, "file:") {
		if err := os.MkdirAll(filepath.Dir(dbPath), 0o700); err != nil {
			return nil, fmt.Errorf("create memory store dir: %w", err)
		}
	}
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		return nil, fmt.Errorf("open memory sqlite: %w", err)
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)

	s := &Store{db: db, dbPath: dbPath}
	if err := s.initSchema(); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

// Path returns the underlying SQLite file path.
func (s *Store) Path() string { return s.dbPath }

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

func (s *Store) initSchema() error {
	const schema = `
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA busy_timeout = 5000;

CREATE TABLE IF NOT EXISTS memory_meta (
	key TEXT PRIMARY KEY,
	value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS notes (
	path TEXT PRIMARY KEY,
	title TEXT NOT NULL,
	layer TEXT NOT NULL,
	note_type TEXT NOT NULL DEFAULT '',
	tags_json TEXT NOT NULL DEFAULT '[]',
	aliases_json TEXT NOT NULL DEFAULT '[]',
	confidence TEXT NOT NULL DEFAULT '',
	reviewed INTEGER NOT NULL DEFAULT 0,
	created TEXT NOT NULL DEFAULT '',
	updated TEXT NOT NULL DEFAULT '',
	sources_json TEXT NOT NULL DEFAULT '[]',
	line_count INTEGER NOT NULL DEFAULT 0,
	mtime_ms INTEGER NOT NULL DEFAULT 0,
	size_bytes INTEGER NOT NULL DEFAULT 0,
	body TEXT NOT NULL DEFAULT ''
);

CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
	path UNINDEXED,
	title,
	aliases,
	tags,
	body,
	tokenize='unicode61'
);

CREATE TABLE IF NOT EXISTS note_chunks (
	chunk_id TEXT PRIMARY KEY,
	path TEXT NOT NULL,
	ordinal INTEGER NOT NULL,
	heading_path TEXT NOT NULL DEFAULT '',
	start_line INTEGER NOT NULL,
	end_line INTEGER NOT NULL,
	content TEXT NOT NULL,
	char_count INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_note_chunks_path ON note_chunks(path, ordinal);

CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_fts USING fts5(
	chunk_id UNINDEXED,
	path UNINDEXED,
	title,
	heading_path,
	meta_tokens,
	body,
	tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_vocab USING fts5vocab(note_chunks_fts, row);

CREATE TABLE IF NOT EXISTS note_links (
	source_path TEXT NOT NULL,
	raw_target TEXT NOT NULL,
	resolved_path TEXT,
	exists_flag INTEGER NOT NULL DEFAULT 0,
	alias TEXT
);

CREATE INDEX IF NOT EXISTS idx_note_links_source ON note_links(source_path);
CREATE INDEX IF NOT EXISTS idx_note_links_resolved ON note_links(resolved_path);

CREATE TABLE IF NOT EXISTS inbox_items (
	id TEXT PRIMARY KEY,
	kind TEXT NOT NULL,
	title TEXT NOT NULL,
	content TEXT NOT NULL,
	why TEXT NOT NULL DEFAULT '',
	project TEXT NOT NULL DEFAULT '',
	target_path TEXT NOT NULL DEFAULT '',
	session_global_id TEXT NOT NULL DEFAULT '',
	tags_json TEXT NOT NULL DEFAULT '[]',
	status TEXT NOT NULL DEFAULT 'pending',
	created_at_ms INTEGER NOT NULL,
	updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_inbox_status_created ON inbox_items(status, created_at_ms DESC);

CREATE TABLE IF NOT EXISTS distilled_sessions (
	session_global_id TEXT PRIMARY KEY,
	distilled_updated_at_ms INTEGER NOT NULL,
	target_date TEXT NOT NULL DEFAULT '',
	run_id TEXT NOT NULL DEFAULT '',
	distilled_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_distilled_sessions_date ON distilled_sessions(target_date);
`
	if _, err := s.db.Exec(schema); err != nil {
		return fmt.Errorf("init memory schema: %w", err)
	}
	// Safe migration for existing databases missing target_path.
	cols, err := s.tableColumns("inbox_items")
	if err != nil {
		return err
	}
	if !cols["target_path"] {
		if _, err := s.db.Exec(`ALTER TABLE inbox_items ADD COLUMN target_path TEXT NOT NULL DEFAULT '';`); err != nil {
			return fmt.Errorf("migrate inbox target_path: %w", err)
		}
	}
	if err := s.ensureSchemaV2MigratedLocked(); err != nil {
		return fmt.Errorf("migrate memory schema v2: %w", err)
	}
	return nil
}

func (s *Store) ensureSchemaV2MigratedLocked() error {
	if s.db == nil {
		return nil
	}
	if s.getMetaLocked("index_schema_version") == memoryIndexSchemaVersion {
		return nil
	}

	var noteCount int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM notes;`).Scan(&noteCount); err != nil {
		return err
	}
	if noteCount == 0 {
		s.setMetaLocked("index_schema_version", memoryIndexSchemaVersion)
		return nil
	}

	type legacyNote struct {
		path      string
		title     string
		tags      []string
		aliases   []string
		lineCount int
		body      string
	}
	rows, err := s.db.Query(`SELECT path, title, tags_json, aliases_json, line_count, body FROM notes;`)
	if err != nil {
		return err
	}
	var notes []legacyNote
	for rows.Next() {
		var ln legacyNote
		var tagsJSON, aliasesJSON string
		if err := rows.Scan(&ln.path, &ln.title, &tagsJSON, &aliasesJSON, &ln.lineCount, &ln.body); err != nil {
			_ = rows.Close()
			return err
		}
		ln.tags = decodeStringArray(tagsJSON)
		ln.aliases = decodeStringArray(aliasesJSON)
		notes = append(notes, ln)
	}
	if err := rows.Close(); err != nil {
		return err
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

	if _, err := tx.Exec(`DELETE FROM note_chunks;`); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM note_chunks_fts;`); err != nil {
		return err
	}

	for _, ln := range notes {
		fmOffset := ln.lineCount - ExactLineCount(ln.body)
		if fmOffset < 0 {
			fmOffset = 0
		}
		chunks := ChunkMarkdownNote(ln.path, ln.body, fmOffset)
		metaText := joinMetaTokens(ln.aliases, ln.tags)
		if err := insertNoteChunksTx(tx, ln.title, metaText, chunks); err != nil {
			return err
		}
	}

	if _, err := tx.Exec(`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`,
		"index_schema_version", memoryIndexSchemaVersion); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	tx = nil
	return nil
}

func joinMetaTokens(aliases, tags []string) string {
	parts := make([]string, 0, len(aliases)+len(tags))
	for _, a := range aliases {
		if s := strings.TrimSpace(a); s != "" {
			parts = append(parts, s)
		}
	}
	for _, t := range tags {
		if s := strings.TrimSpace(t); s != "" {
			parts = append(parts, s)
		}
	}
	return strings.Join(parts, " ")
}

func insertNoteChunksTx(tx *sql.Tx, title, metaText string, chunks []NoteChunk) error {
	titleTokens := store.TokenizeForMemoryFTS(title)
	metaTokens := store.TokenizeForMemoryFTS(metaText)
	for _, ch := range chunks {
		if _, err := tx.Exec(`
			INSERT INTO note_chunks (chunk_id, path, ordinal, heading_path, start_line, end_line, content, char_count)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?);
		`, ch.ChunkID, ch.Path, ch.Ordinal, ch.HeadingPath, ch.StartLine, ch.EndLine, ch.Content, ch.CharCount); err != nil {
			return err
		}
		if _, err := tx.Exec(`
			INSERT INTO note_chunks_fts (chunk_id, path, title, heading_path, meta_tokens, body)
			VALUES (?, ?, ?, ?, ?, ?);
		`,
			ch.ChunkID,
			ch.Path,
			titleTokens,
			store.TokenizeForMemoryFTS(ch.HeadingPath),
			metaTokens,
			store.TokenizeForMemoryFTS(ch.Content),
		); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) tableColumns(table string) (map[string]bool, error) {
	rows, err := s.db.Query(`PRAGMA table_info(` + table + `);`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	cols := map[string]bool{}
	for rows.Next() {
		var cid, notNull, pk int
		var name, colType string
		var dflt sql.NullString
		if err := rows.Scan(&cid, &name, &colType, &notNull, &dflt, &pk); err != nil {
			return nil, err
		}
		cols[strings.ToLower(name)] = true
	}
	return cols, rows.Err()
}

// Meta & Watermarks

func (s *Store) GetMeta(key string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.getMetaLocked(key)
}

func (s *Store) getMetaLocked(key string) string {
	if s.db == nil {
		return ""
	}
	var val string
	if err := s.db.QueryRow(`SELECT value FROM memory_meta WHERE key = ? LIMIT 1;`, key).Scan(&val); err != nil {
		return ""
	}
	return val
}

func (s *Store) SetMeta(key, value string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.setMetaLocked(key, value)
}

func (s *Store) setMetaLocked(key, value string) {
	if s.db == nil {
		return
	}
	_, _ = s.db.Exec(`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`, key, value)
}

func (s *Store) LastDailyCursorMs() int64 {
	v, _ := strconv.ParseInt(s.GetMeta("last_daily_cursor_ms"), 10, 64)
	return v
}

func (s *Store) SetLastDailyCursorMs(v int64) {
	if v < 0 {
		v = 0
	}
	s.SetMeta("last_daily_cursor_ms", strconv.FormatInt(v, 10))
}

func (s *Store) LastWeeklyCursorMs() int64 {
	v, _ := strconv.ParseInt(s.GetMeta("last_weekly_cursor_ms"), 10, 64)
	return v
}

func (s *Store) SetLastWeeklyCursorMs(v int64) {
	if v < 0 {
		v = 0
	}
	s.SetMeta("last_weekly_cursor_ms", strconv.FormatInt(v, 10))
}

func (s *Store) LastIndexedAtMs() int64 {
	v, _ := strconv.ParseInt(s.GetMeta("last_indexed_at_ms"), 10, 64)
	return v
}

// ReindexVault incrementally indexes all Markdown notes in vaultPath and rebuilds the wikilink graph.
func (s *Store) ReindexVault(vaultPath string, forceFull bool) (ReindexResult, error) {
	trimmed := strings.TrimSpace(vaultPath)
	if !VaultExists(trimmed) {
		return ReindexResult{OK: true}, nil
	}
	absVault, err := filepath.Abs(trimmed)
	if err != nil {
		absVault = trimmed
	}

	type diskFile struct {
		relPath   string
		absPath   string
		mtimeMs   int64
		sizeBytes int64
	}
	var diskFiles []diskFile
	_ = filepath.WalkDir(absVault, func(p string, d fs.DirEntry, werr error) error {
		if werr != nil {
			return nil
		}
		name := d.Name()
		if p != absVault && strings.HasPrefix(name, ".") {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			return nil
		}
		if strings.ToLower(filepath.Ext(name)) != ".md" {
			return nil
		}
		info, ierr := d.Info()
		if ierr != nil {
			return nil
		}
		rel, rerr := filepath.Rel(absVault, p)
		if rerr != nil {
			return nil
		}
		diskFiles = append(diskFiles, diskFile{
			relPath:   NormalizeRelativePath(rel),
			absPath:   p,
			mtimeMs:   info.ModTime().UnixMilli(),
			sizeBytes: info.Size(),
		})
		return nil
	})

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return ReindexResult{}, errors.New("memory store closed")
	}

	storedVault := s.getMetaLocked("vault_path")
	mustFull := forceFull || (storedVault != "" && storedVault != absVault)

	type cursor struct {
		mtimeMs   int64
		sizeBytes int64
	}
	existing := map[string]cursor{}
	if !mustFull {
		rows, err := s.db.Query(`SELECT path, mtime_ms, size_bytes FROM notes;`)
		if err != nil {
			return ReindexResult{}, err
		}
		for rows.Next() {
			var p string
			var c cursor
			if err := rows.Scan(&p, &c.mtimeMs, &c.sizeBytes); err == nil {
				existing[p] = c
			}
		}
		_ = rows.Close()
	}

	diskPaths := make(map[string]bool, len(diskFiles))
	for _, f := range diskFiles {
		diskPaths[f.relPath] = true
	}

	tx, err := s.db.Begin()
	if err != nil {
		return ReindexResult{}, err
	}
	defer func() {
		if tx != nil {
			_ = tx.Rollback()
		}
	}()

	indexed := 0
	removed := 0
	if mustFull {
		for _, stmt := range []string{`DELETE FROM notes;`, `DELETE FROM notes_fts;`, `DELETE FROM note_chunks;`, `DELETE FROM note_chunks_fts;`, `DELETE FROM note_links;`} {
			if _, err := tx.Exec(stmt); err != nil {
				return ReindexResult{}, err
			}
		}
	} else {
		for oldPath := range existing {
			if !diskPaths[oldPath] {
				if _, err := tx.Exec(`DELETE FROM notes WHERE path = ?;`, oldPath); err != nil {
					return ReindexResult{}, err
				}
				if _, err := tx.Exec(`DELETE FROM notes_fts WHERE path = ?;`, oldPath); err != nil {
					return ReindexResult{}, err
				}
				if _, err := tx.Exec(`DELETE FROM note_chunks WHERE path = ?;`, oldPath); err != nil {
					return ReindexResult{}, err
				}
				if _, err := tx.Exec(`DELETE FROM note_chunks_fts WHERE path = ?;`, oldPath); err != nil {
					return ReindexResult{}, err
				}
				removed++
			}
		}
	}

	for _, f := range diskFiles {
		if !mustFull {
			if cur, ok := existing[f.relPath]; ok && cur.mtimeMs == f.mtimeMs && cur.sizeBytes == f.sizeBytes {
				continue
			}
		}
		rawBytes, rerr := os.ReadFile(f.absPath)
		if rerr != nil {
			continue
		}
		rawText := string(rawBytes)
		parsed := ParseFrontmatter(rawText)
		title := ExtractTitle(parsed.Body, f.relPath)
		layer := ClassifyLayer(f.relPath)
		lineCount := ExactLineCount(rawText)

		if _, err := tx.Exec(`
			INSERT INTO notes (
				path, title, layer, note_type, tags_json, aliases_json, confidence,
				reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
			) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT(path) DO UPDATE SET
				title = excluded.title,
				layer = excluded.layer,
				note_type = excluded.note_type,
				tags_json = excluded.tags_json,
				aliases_json = excluded.aliases_json,
				confidence = excluded.confidence,
				reviewed = excluded.reviewed,
				created = excluded.created,
				updated = excluded.updated,
				sources_json = excluded.sources_json,
				line_count = excluded.line_count,
				mtime_ms = excluded.mtime_ms,
				size_bytes = excluded.size_bytes,
				body = excluded.body;
		`,
			f.relPath, title, layer, parsed.NoteType,
			encodeStringArray(parsed.Tags), encodeStringArray(parsed.Aliases),
			parsed.Confidence, boolToInt(parsed.Reviewed),
			parsed.Created, parsed.Updated, encodeStringArray(parsed.Sources),
			lineCount, f.mtimeMs, f.sizeBytes, parsed.Body,
		); err != nil {
			return ReindexResult{}, err
		}

		if _, err := tx.Exec(`DELETE FROM notes_fts WHERE path = ?;`, f.relPath); err != nil {
			return ReindexResult{}, err
		}
		if _, err := tx.Exec(`INSERT INTO notes_fts(path, title, aliases, tags, body) VALUES (?, ?, ?, ?, ?);`,
			f.relPath,
			store.TokenizeForFTS(title),
			store.TokenizeForFTS(strings.Join(parsed.Aliases, " ")),
			store.TokenizeForFTS(strings.Join(parsed.Tags, " ")),
			store.TokenizeForFTS(parsed.Body),
		); err != nil {
			return ReindexResult{}, err
		}
		if _, err := tx.Exec(`DELETE FROM note_chunks WHERE path = ?;`, f.relPath); err != nil {
			return ReindexResult{}, err
		}
		if _, err := tx.Exec(`DELETE FROM note_chunks_fts WHERE path = ?;`, f.relPath); err != nil {
			return ReindexResult{}, err
		}
		chunks := ChunkMarkdownNote(f.relPath, rawText, -1)
		if err := insertNoteChunksTx(tx, title, joinMetaTokens(parsed.Aliases, parsed.Tags), chunks); err != nil {
			return ReindexResult{}, err
		}
		indexed++
	}

	if mustFull || indexed > 0 || removed > 0 {
		if err := rebuildLinksTx(tx); err != nil {
			return ReindexResult{}, err
		}
	}

	if _, err := tx.Exec(`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`, "vault_path", absVault); err != nil {
		return ReindexResult{}, err
	}
	if _, err := tx.Exec(`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`, "last_indexed_at_ms", strconv.FormatInt(time.Now().UnixMilli(), 10)); err != nil {
		return ReindexResult{}, err
	}
	if _, err := tx.Exec(`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`, "index_schema_version", memoryIndexSchemaVersion); err != nil {
		return ReindexResult{}, err
	}

	if err := tx.Commit(); err != nil {
		return ReindexResult{}, err
	}
	tx = nil
	return ReindexResult{OK: true, Indexed: indexed, Removed: removed, Total: len(diskFiles)}, nil
}

func rebuildLinksTx(tx *sql.Tx) error {
	rows, err := tx.Query(`SELECT path, aliases_json, body FROM notes;`)
	if err != nil {
		return err
	}
	type noteBody struct {
		path string
		body string
	}
	exactPaths := map[string]bool{}
	lowerPathMap := map[string]string{}
	lowerStemMap := map[string][]string{}
	lowerAliasMap := map[string]string{}
	var bodies []noteBody

	for rows.Next() {
		var p, aliasesJSON, body string
		if err := rows.Scan(&p, &aliasesJSON, &body); err != nil {
			_ = rows.Close()
			return err
		}
		exactPaths[p] = true
		lowerPathMap[strings.ToLower(p)] = p
		base := strings.ToLower(path.Base(p))
		stem := strings.TrimSuffix(base, ".md")
		lowerStemMap[stem] = append(lowerStemMap[stem], p)
		for _, a := range decodeStringArray(aliasesJSON) {
			k := strings.ToLower(strings.TrimSpace(a))
			if k != "" && lowerAliasMap[k] == "" {
				lowerAliasMap[k] = p
			}
		}
		bodies = append(bodies, noteBody{path: p, body: body})
	}
	if err := rows.Close(); err != nil {
		return err
	}

	if _, err := tx.Exec(`DELETE FROM note_links;`); err != nil {
		return err
	}
	for _, nb := range bodies {
		for _, l := range ExtractWikilinks(nb.body) {
			resolved := ResolveWikilinkTarget(l.Target, exactPaths, lowerPathMap, lowerStemMap, lowerAliasMap)
			var resArg sql.NullString
			if resolved != "" {
				resArg = sql.NullString{String: resolved, Valid: true}
			}
			var aliasArg sql.NullString
			if l.Alias != "" {
				aliasArg = sql.NullString{String: l.Alias, Valid: true}
			}
			if _, err := tx.Exec(`INSERT INTO note_links(source_path, raw_target, resolved_path, exists_flag, alias) VALUES (?, ?, ?, ?, ?);`,
				nb.path, l.RawTarget, resArg, boolToInt(resolved != ""), aliasArg,
			); err != nil {
				return err
			}
		}
	}
	return nil
}

// TotalNoteCount returns the number of indexed Markdown notes.
func (s *Store) TotalNoteCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0
	}
	var c int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM notes;`).Scan(&c)
	return c
}

// CountsByLayer returns indexed note counts keyed by knowledge layer.
func (s *Store) CountsByLayer() map[string]int {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := map[string]int{}
	if s.db == nil {
		return out
	}
	rows, err := s.db.Query(`SELECT layer, COUNT(*) FROM notes GROUP BY layer;`)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var layer string
		var c int
		if err := rows.Scan(&layer, &c); err == nil {
			out[layer] = c
		}
	}
	return out
}

// AllNotes returns all indexed notes ordered by path.
func (s *Store) AllNotes(includeBody bool) []NoteRecord {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return []NoteRecord{}
	}
	inc, out := s.fetchLinkCountsLocked()
	rows, err := s.db.Query(`
		SELECT path, title, layer, note_type, tags_json, aliases_json, confidence,
		       reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
		FROM notes ORDER BY path ASC;
	`)
	if err != nil {
		return []NoteRecord{}
	}
	defer rows.Close()
	var results []NoteRecord
	for rows.Next() {
		if n, err := scanNoteRow(rows, "", includeBody, inc, out); err == nil {
			results = append(results, n)
		}
	}
	if results == nil {
		return []NoteRecord{}
	}
	return results
}

// AllLinksBySource returns the full wikilink graph grouped by source path plus incoming counts.
func (s *Store) AllLinksBySource() (map[string][]LinkInfo, map[string]int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	bySource := map[string][]LinkInfo{}
	incoming := map[string]int{}
	if s.db == nil {
		return bySource, incoming
	}
	rows, err := s.db.Query(`SELECT source_path, raw_target, resolved_path, exists_flag, alias FROM note_links;`)
	if err != nil {
		return bySource, incoming
	}
	defer rows.Close()
	for rows.Next() {
		var src, raw string
		var resolved, alias sql.NullString
		var exists int
		if err := rows.Scan(&src, &raw, &resolved, &exists, &alias); err != nil {
			continue
		}
		target := raw
		if idx := strings.IndexByte(raw, '|'); idx >= 0 {
			target = strings.TrimSpace(strings.ReplaceAll(raw[:idx], `\`, ""))
		}
		info := LinkInfo{
			Target:       target,
			RawTarget:    raw,
			ResolvedPath: resolved.String,
			Exists:       exists != 0,
			Alias:        alias.String,
		}
		bySource[src] = append(bySource[src], info)
		if info.Exists && info.ResolvedPath != "" {
			incoming[info.ResolvedPath]++
		}
	}
	return bySource, incoming
}

// SearchNotes executes FTS5 chunk-level (code subword + CJK bigram + prefix) search
// with column-weighted BM25, optional dual-track two-hop expansion, note/passage modes,
// structured & smart filters.
func (s *Store) SearchNotes(filter SearchFilter) SearchResponse {
	trimmed := strings.TrimSpace(filter.Query)
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	} else if limit > 500 {
		limit = 500
	}
	mode := normalizeSearchMode(filter.Mode)
	hops := 1
	if filter.Hops >= 2 {
		hops = 2
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return SearchResponse{OK: true, Query: trimmed, Items: []NoteRecord{}, Hops: 1, Mode: mode}
	}
	_ = s.ensureSchemaV2MigratedLocked()

	inc, out := s.fetchLinkCountsLocked()
	if hops >= 2 && trimmed != "" {
		return s.searchNotesMultiHopLocked(trimmed, filter, limit, mode, inc, out)
	}

	conds, args := buildNoteFilterConds(filter)

	useLike := trimmed != "" && store.ContainsSingleCharCJKToken(trimmed)
	ftsQuery := ""
	if trimmed != "" {
		ftsQuery = store.BuildFTSMatchQuery(trimmed)
	}
	useFTS := trimmed != "" && !useLike && ftsQuery != ""

	if useFTS {
		ftsConds := append([]string{"note_chunks_fts MATCH ?"}, conds...)
		ftsArgs := append([]any{ftsQuery}, args...)
		querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
			n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body,
			c.chunk_id, c.heading_path, c.start_line, c.end_line, c.content,
			bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) AS score_rank
			FROM note_chunks_fts f
			JOIN note_chunks c ON c.chunk_id = f.chunk_id
			JOIN notes n ON n.path = c.path
			WHERE ` + strings.Join(ftsConds, " AND ") + `
			ORDER BY score_rank ASC, n.mtime_ms DESC, c.ordinal ASC;`

		rows, err := s.db.Query(querySQL, ftsArgs...)
		if err != nil {
			return SearchResponse{OK: true, Query: trimmed, TotalMatched: 0, Items: []NoteRecord{}, Hops: 1, Mode: mode}
		}
		defer rows.Close()

		noteIdx := map[string]int{}
		var ordered []NoteRecord
		var passages []MatchedChunk
		wantPassages := mode == "passages" || mode == "hybrid"
		for rows.Next() {
			var n NoteRecord
			var tagsJSON, aliasesJSON, sourcesJSON, body string
			var reviewed int
			var chunkID, headingPath, chunkContent string
			var startLine, endLine int
			var bm25Val float64
			if err := rows.Scan(
				&n.Path, &n.Title, &n.Layer, &n.NoteType, &tagsJSON, &aliasesJSON, &n.Confidence,
				&reviewed, &n.Created, &n.Updated, &sourcesJSON, &n.LineCount, &n.MtimeMs, &n.SizeBytes, &body,
				&chunkID, &headingPath, &startLine, &endLine, &chunkContent, &bm25Val,
			); err != nil {
				continue
			}
			score := -bm25Val
			if math.IsNaN(score) || math.IsInf(score, 0) {
				score = 0
			}
			chunkSnippet := makeSnippet(chunkContent, trimmed, n.Title)
			mc := MatchedChunk{
				ChunkID:     chunkID,
				Path:        n.Path,
				HeadingPath: headingPath,
				StartLine:   startLine,
				EndLine:     endLine,
				Snippet:     chunkSnippet,
				Score:       score,
				Hop:         1,
			}
			if wantPassages && len(passages) < limit {
				passages = append(passages, mc)
			}

			if idx, exists := noteIdx[n.Path]; exists {
				if len(ordered[idx].MatchedChunks) < 3 {
					ordered[idx].MatchedChunks = append(ordered[idx].MatchedChunks, mc)
				}
				continue
			}

			n.Tags = decodeStringArray(tagsJSON)
			n.Aliases = decodeStringArray(aliasesJSON)
			n.Sources = decodeStringArray(sourcesJSON)
			n.Reviewed = reviewed != 0
			n.Snippet = formatChunkSnippet(headingPath, startLine, endLine, chunkSnippet)
			n.IncomingLinkCount = inc[n.Path]
			n.OutgoingLinkCount = out[n.Path]
			n.MatchedChunks = []MatchedChunk{mc}
			noteIdx[n.Path] = len(ordered)
			ordered = append(ordered, n)
		}

		total := len(ordered)
		items := ordered
		if items == nil {
			items = []NoteRecord{}
		} else if len(items) > limit {
			items = items[:limit]
		}
		return SearchResponse{OK: true, Query: trimmed, TotalMatched: total, Items: items, Hops: 1, Mode: mode, Passages: passages}
	}

	if trimmed != "" {
		pat := "%" + store.EscapeLikePattern(trimmed) + "%"
		conds = append([]string{`(n.title LIKE ? ESCAPE '\' OR n.path LIKE ? ESCAPE '\' OR n.body LIKE ? ESCAPE '\' OR n.aliases_json LIKE ? ESCAPE '\' OR n.tags_json LIKE ? ESCAPE '\')`}, conds...)
		args = append([]any{pat, pat, pat, pat, pat}, args...)
	}

	where := ""
	if len(conds) > 0 {
		where = " WHERE " + strings.Join(conds, " AND ")
	}
	order := " ORDER BY n.mtime_ms DESC, n.path ASC"

	var total int
	countSQL := "SELECT COUNT(*) FROM notes n" + where + ";"
	_ = s.db.QueryRow(countSQL, args...).Scan(&total)

	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
		FROM notes n` + where + order + fmt.Sprintf(" LIMIT %d;", limit)
	rows, err := s.db.Query(querySQL, args...)
	if err != nil {
		return SearchResponse{OK: true, Query: trimmed, TotalMatched: 0, Items: []NoteRecord{}, Hops: 1, Mode: mode}
	}
	defer rows.Close()

	items := []NoteRecord{}
	for rows.Next() {
		if n, err := scanNoteRow(rows, trimmed, false, inc, out); err == nil {
			items = append(items, n)
		}
	}
	var passages []MatchedChunk
	wantPassages := mode == "passages" || mode == "hybrid"
	if trimmed != "" && len(items) > 0 {
		pat := "%" + store.EscapeLikePattern(trimmed) + "%"
		for i := range items {
			chunks := s.findMatchingChunksLikeLocked(items[i].Path, items[i].Title, trimmed, pat, 3)
			if len(chunks) > 0 {
				items[i].MatchedChunks = chunks
				top := chunks[0]
				items[i].Snippet = formatChunkSnippet(top.HeadingPath, top.StartLine, top.EndLine, top.Snippet)
				if wantPassages {
					for _, mc := range chunks {
						if len(passages) < limit {
							passages = append(passages, mc)
						}
					}
				}
			}
		}
	}
	return SearchResponse{OK: true, Query: trimmed, TotalMatched: total, Items: items, Hops: 1, Mode: mode, Passages: passages}
}

func buildNoteFilterConds(filter SearchFilter) ([]string, []any) {
	var conds []string
	var args []any
	layer := strings.TrimSpace(filter.Layer)
	if layer != "" && !strings.EqualFold(layer, "all") {
		if strings.Contains(layer, "/") {
			// Support Wiki subfolder filter such as "wiki/Concepts" or "10-Wiki/Concepts"
			sub := NormalizeRelativePath(layer)
			if strings.HasPrefix(strings.ToLower(sub), "wiki/") {
				sub = "10-Wiki/" + sub[5:]
			}
			conds = append(conds, `LOWER(n.path) LIKE LOWER(?) ESCAPE '\'`)
			args = append(args, store.EscapeLikePattern(strings.TrimSuffix(sub, "/"))+"/%")
		} else {
			conds = append(conds, "LOWER(n.layer) = LOWER(?)")
			args = append(args, layer)
		}
	}
	if nt := strings.TrimSpace(filter.NoteType); nt != "" {
		conds = append(conds, "LOWER(n.note_type) = LOWER(?)")
		args = append(args, nt)
	}
	if tag := strings.TrimSpace(filter.Tag); tag != "" {
		conds = append(conds, `LOWER(n.tags_json) LIKE LOWER(?) ESCAPE '\'`)
		args = append(args, `%"`+store.EscapeLikePattern(tag)+`"%`)
	}
	if filter.Reviewed != nil {
		conds = append(conds, "n.reviewed = ?")
		args = append(args, boolToInt(*filter.Reviewed))
	}

	switch strings.ToLower(strings.TrimSpace(filter.Smart)) {
	case "unreviewed":
		conds = append(conds, "n.reviewed = 0")
	case "low_confidence":
		conds = append(conds, "LOWER(n.confidence) = 'low'")
	case "from_session":
		conds = append(conds, "(n.sources_json != '[]' OR n.body LIKE '%session:%' OR n.body LIKE '%来源%会话%')")
	case "updated_7d":
		cutoffMs := time.Now().Add(-7 * 24 * time.Hour).UnixMilli()
		conds = append(conds, "n.mtime_ms >= ?")
		args = append(args, cutoffMs)
	}
	return conds, args
}

func (s *Store) findMatchingChunksLikeLocked(notePath, noteTitle, query, likePattern string, maxChunks int) []MatchedChunk {
	rows, err := s.db.Query(`
		SELECT chunk_id, heading_path, start_line, end_line, content
		FROM note_chunks
		WHERE path = ? AND (content LIKE ? ESCAPE '\' OR heading_path LIKE ? ESCAPE '\')
		ORDER BY ordinal ASC
		LIMIT ?;
	`, notePath, likePattern, likePattern, maxChunks)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []MatchedChunk
	for rows.Next() {
		var mc MatchedChunk
		var content string
		if err := rows.Scan(&mc.ChunkID, &mc.HeadingPath, &mc.StartLine, &mc.EndLine, &content); err != nil {
			continue
		}
		mc.Path = notePath
		mc.Snippet = makeSnippet(content, query, noteTitle)
		mc.Score = 1.0
		mc.Hop = 1
		out = append(out, mc)
	}
	return out
}

func formatChunkSnippet(headingPath string, startLine, endLine int, snippet string) string {
	var prefix string
	if strings.TrimSpace(headingPath) != "" {
		prefix = fmt.Sprintf("[%s · L%d-L%d]", headingPath, startLine, endLine)
	} else {
		prefix = fmt.Sprintf("[L%d-L%d]", startLine, endLine)
	}
	if strings.TrimSpace(snippet) == "" {
		return prefix
	}
	return prefix + " " + snippet
}

// GetNote resolves ref (path, stem, or alias) and returns the full note record (body truncated to maxChars).
func (s *Store) GetNote(ref string, maxChars int) (*NoteRecord, bool) {
	if maxChars < 200 {
		maxChars = 200
	} else if maxChars > 100_000 {
		maxChars = 100_000
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, false
	}
	resolved := s.resolveRefLocked(ref)
	if resolved == "" {
		return nil, false
	}
	inc, out := s.fetchLinkCountsLocked()
	row := s.db.QueryRow(`
		SELECT path, title, layer, note_type, tags_json, aliases_json, confidence,
		       reviewed, created, updated, sources_json, line_count, mtime_ms, size_bytes, body
		FROM notes WHERE path = ? LIMIT 1;
	`, resolved)
	n, err := scanNoteRow(row, "", true, inc, out)
	if err != nil {
		return nil, false
	}
	runes := []rune(n.Body)
	if len(runes) > maxChars {
		n.Body = string(runes[:maxChars]) + "\n\n... [truncated]"
	}
	return &n, true
}

// GetLinks returns outgoing, incoming, and broken wikilinks for the note identified by ref.
func (s *Store) GetLinks(ref string) (*LinksResponse, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, false
	}
	resolved := s.resolveRefLocked(ref)
	if resolved == "" {
		return nil, false
	}
	title := strings.TrimSuffix(path.Base(resolved), ".md")
	_ = s.db.QueryRow(`SELECT title FROM notes WHERE path = ? LIMIT 1;`, resolved).Scan(&title)

	outgoing := []LinkInfo{}
	broken := []LinkInfo{}
	rows, err := s.db.Query(`SELECT raw_target, resolved_path, exists_flag, alias FROM note_links WHERE source_path = ?;`, resolved)
	if err == nil {
		for rows.Next() {
			var raw string
			var dest, alias sql.NullString
			var exists int
			if rows.Scan(&raw, &dest, &exists, &alias) == nil {
				target := strings.TrimSpace(strings.ReplaceAll(strings.SplitN(raw, "|", 2)[0], `\`, ""))
				info := LinkInfo{
					Target:       target,
					RawTarget:    raw,
					ResolvedPath: dest.String,
					Exists:       exists != 0,
					Alias:        alias.String,
				}
				outgoing = append(outgoing, info)
				if !info.Exists {
					broken = append(broken, info)
				}
			}
		}
		_ = rows.Close()
	}

	incoming := []LinkInfo{}
	inRows, err := s.db.Query(`SELECT source_path, raw_target, alias FROM note_links WHERE resolved_path = ? AND exists_flag = 1;`, resolved)
	if err == nil {
		for inRows.Next() {
			var src, raw string
			var alias sql.NullString
			if inRows.Scan(&src, &raw, &alias) == nil {
				incoming = append(incoming, LinkInfo{
					Target:       src,
					RawTarget:    raw,
					ResolvedPath: src,
					Exists:       true,
					Alias:        alias.String,
				})
			}
		}
		_ = inRows.Close()
	}

	return &LinksResponse{
		OK:       true,
		Path:     resolved,
		Title:    title,
		Outgoing: outgoing,
		Incoming: incoming,
		Broken:   broken,
	}, true
}

func (s *Store) resolveRefLocked(ref string) string {
	trimmed := NormalizeRelativePath(strings.TrimSpace(ref))
	if trimmed == "" {
		return ""
	}
	rows, err := s.db.Query(`SELECT path, aliases_json FROM notes;`)
	if err != nil {
		return ""
	}
	defer rows.Close()
	exactPaths := map[string]bool{}
	lowerPathMap := map[string]string{}
	lowerStemMap := map[string][]string{}
	lowerAliasMap := map[string]string{}
	for rows.Next() {
		var p, aliasesJSON string
		if rows.Scan(&p, &aliasesJSON) != nil {
			continue
		}
		exactPaths[p] = true
		lowerPathMap[strings.ToLower(p)] = p
		stem := strings.TrimSuffix(strings.ToLower(path.Base(p)), ".md")
		lowerStemMap[stem] = append(lowerStemMap[stem], p)
		for _, a := range decodeStringArray(aliasesJSON) {
			k := strings.ToLower(strings.TrimSpace(a))
			if k != "" && lowerAliasMap[k] == "" {
				lowerAliasMap[k] = p
			}
		}
	}
	return ResolveWikilinkTarget(trimmed, exactPaths, lowerPathMap, lowerStemMap, lowerAliasMap)
}

// BuildContext assembles L0 memory context (profile, devices, hot, project decisions, overview).
func (s *Store) BuildContext(vaultPath string, cfg Config, project string, maxChars int) ContextResponse {
	if maxChars < 500 {
		maxChars = 8000
	} else if maxChars > 50_000 {
		maxChars = 50_000
	}
	projectTrimmed := strings.TrimSpace(project)
	projectFilter := strings.ToLower(projectTrimmed)
	candidates := []struct {
		relPath string
		title   string
	}{
		{"20-Memory/profile.md", "Profile"},
		{"20-Memory/devices.md", "Devices"},
		{"20-Memory/hot.md", "Hot Memory"},
		{"20-Memory/decisions.md", "Decisions (ADR)"},
		{"10-Wiki/overview.md", "Wiki Overview"},
	}
	if projectTrimmed != "" && !strings.ContainsAny(projectTrimmed, `/\`) && !strings.Contains(projectTrimmed, "..") {
		candidates = append(candidates, struct {
			relPath string
			title   string
		}{"10-Wiki/Projects/" + projectTrimmed + ".md", "Project: " + projectTrimmed})
	}
	hotLines := HotLineCount(vaultPath)
	sections := []ContextSection{}
	used := 0
	truncated := false

	for _, c := range candidates {
		raw, err := os.ReadFile(filepath.Join(vaultPath, filepath.FromSlash(c.relPath)))
		if err != nil {
			continue
		}
		body := ParseFrontmatter(string(raw)).Body
		if c.relPath == "20-Memory/decisions.md" && projectFilter != "" {
			blocks := strings.Split(body, "\n## ")
			var matched []string
			for i, b := range blocks {
				if i == 0 {
					continue
				}
				if strings.Contains(strings.ToLower(b), projectFilter) {
					matched = append(matched, "## "+b)
				}
			}
			body = strings.Join(matched, "\n\n")
		}
		if strings.TrimSpace(body) == "" {
			continue
		}
		remaining := maxChars - used
		if remaining <= 80 {
			truncated = true
			break
		}
		secTrunc := false
		bodyRunes := []rune(body)
		if len(bodyRunes) > remaining {
			body = string(bodyRunes[:remaining]) + "\n... [truncated]"
			secTrunc = true
			truncated = true
		}
		charCount := len([]rune(body))
		used += charCount
		sections = append(sections, ContextSection{
			Path:      c.relPath,
			Title:     c.title,
			Content:   body,
			CharCount: charCount,
			Truncated: secTrunc,
		})
	}

	parts := make([]string, 0, len(sections))
	for _, sec := range sections {
		parts = append(parts, fmt.Sprintf("### %s (`%s`)\n\n%s", sec.Title, sec.Path, sec.Content))
	}
	return ContextResponse{
		OK:           true,
		VaultPath:    vaultPath,
		DeviceRole:   cfg.DeviceRole,
		HotLineCount: hotLines,
		HotMaxLines:  cfg.HotMaxLines,
		TotalChars:   used,
		MaxChars:     maxChars,
		Sections:     sections,
		Markdown:     strings.Join(parts, "\n\n---\n\n"),
		Truncated:    truncated,
	}
}

// Staging Inbox CRUD + Similar Note Detection

func (s *Store) findSimilarNoteLocked(title string) (notePath, noteTitle string) {
	trimmed := strings.TrimSpace(title)
	if len([]rune(trimmed)) < 2 || s.db == nil {
		return "", ""
	}

	// 1. Direct normalized title substring match in non-raw/non-template notes first.
	lowerQuery := strings.ToLower(trimmed)
	escaped := store.EscapeLikePattern(trimmed)
	var directPath, directTitle string
	if err := s.db.QueryRow(`
		SELECT path, title FROM notes
		WHERE layer NOT IN ('raw', 'templates')
		  AND (LOWER(title) = LOWER(?) OR LOWER(title) LIKE LOWER(?) ESCAPE '\' OR LOWER(?) LIKE ('%' || LOWER(title) || '%'))
		ORDER BY CASE WHEN LOWER(title) = LOWER(?) THEN 0 ELSE 1 END, LENGTH(title) ASC
		LIMIT 1;
	`, trimmed, "%"+escaped+"%", lowerQuery, trimmed).Scan(&directPath, &directTitle); err == nil {
		if len([]rune(directTitle)) >= 2 {
			return directPath, directTitle
		}
	}

	// 2. FTS5 title-column similarity search (supports CJK bigrams + ASCII words).
	if store.ContainsSingleCharCJKToken(trimmed) {
		return "", ""
	}
	uniqueTokens := extractUniqueTitleTokens(trimmed, 6)
	if len(uniqueTokens) < 2 {
		return "", ""
	}
	orParts := make([]string, 0, len(uniqueTokens))
	queryTokenSet := make(map[string]bool, len(uniqueTokens))
	for _, tok := range uniqueTokens {
		esc := strings.ReplaceAll(tok, `"`, `""`)
		orParts = append(orParts, `title : "`+esc+`"`)
		queryTokenSet[strings.ToLower(tok)] = true
	}
	orExpr := strings.Join(orParts, " OR ")
	var p, t string
	if err := s.db.QueryRow(`
		SELECT n.path, n.title FROM notes n
		JOIN notes_fts f ON f.path = n.path
		WHERE n.layer NOT IN ('raw', 'templates')
		  AND notes_fts MATCH ?
		ORDER BY bm25(notes_fts, 10.0, 5.0, 2.0, 0.5) ASC
		LIMIT 1;
	`, orExpr).Scan(&p, &t); err != nil {
		return "", ""
	}
	candidateTokens := make(map[string]bool)
	for _, tok := range strings.Fields(store.TokenizeForFTS(t)) {
		candidateTokens[strings.ToLower(tok)] = true
	}
	overlap := 0
	for qTok := range queryTokenSet {
		if candidateTokens[qTok] {
			overlap++
		}
	}
	minOverlap := 2
	if len(queryTokenSet) < minOverlap {
		minOverlap = len(queryTokenSet)
	}
	if overlap >= minOverlap {
		return p, t
	}
	return "", ""
}

func extractUniqueTitleTokens(title string, maxTokens int) []string {
	var parts []string
	seen := map[string]bool{}
	for _, tok := range strings.Fields(store.TokenizeForFTS(title)) {
		clean := strings.TrimSpace(strings.ReplaceAll(tok, `"`, ""))
		if len([]rune(clean)) < 2 {
			continue
		}
		allStop := true
		for _, r := range clean {
			if unicode.IsLetter(r) || unicode.IsDigit(r) {
				allStop = false
				break
			}
		}
		if allStop {
			continue
		}
		low := strings.ToLower(clean)
		if seen[low] {
			continue
		}
		seen[low] = true
		parts = append(parts, clean)
		if maxTokens > 0 && len(parts) >= maxTokens {
			break
		}
	}
	return parts
}

// Propose inserts a new Staging Inbox item and attaches FTS5 similar-note detection if found.
func (s *Store) Propose(req ProposeRequest) (InboxItem, error) {
	title := strings.TrimSpace(req.Title)
	content := strings.TrimSpace(req.Content)
	if title == "" || content == "" {
		return InboxItem{}, errors.New("title and content are required")
	}
	kind := strings.ToLower(strings.TrimSpace(req.Kind))
	if kind == "" {
		kind = ProposalFact
	}
	tags := make([]string, 0, len(req.Tags))
	for _, t := range req.Tags {
		if c := strings.TrimSpace(t); c != "" {
			tags = append(tags, c)
		}
	}
	now := time.Now().UnixMilli()
	item := InboxItem{
		ID:              newID(),
		Kind:            kind,
		Title:           title,
		Content:         content,
		Why:             strings.TrimSpace(req.Why),
		Project:         strings.TrimSpace(req.Project),
		TargetPath:      NormalizeRelativePath(strings.TrimSpace(req.TargetPath)),
		SessionGlobalID: strings.TrimSpace(req.SessionGlobalID),
		Tags:            tags,
		Status:          InboxPending,
		CreatedAtMs:     now,
		UpdatedAtMs:     now,
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return InboxItem{}, errors.New("memory store closed")
	}
	if _, err := s.db.Exec(`
		INSERT INTO inbox_items (
			id, kind, title, content, why, project, target_path, session_global_id,
			tags_json, status, created_at_ms, updated_at_ms
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
	`,
		item.ID, item.Kind, item.Title, item.Content, item.Why, item.Project,
		item.TargetPath, item.SessionGlobalID, encodeStringArray(item.Tags),
		item.Status, item.CreatedAtMs, item.UpdatedAtMs,
	); err != nil {
		return InboxItem{}, err
	}
	item.SimilarNotePath, item.SimilarNoteTitle = s.findSimilarNoteLocked(item.Title)
	return item, nil
}

// ListInbox returns inbox proposals filtered by status ("pending"|"applied"|"discarded"|"all").
func (s *Store) ListInbox(status string, limit int) []InboxItem {
	if limit <= 0 {
		limit = 100
	} else if limit > 500 {
		limit = 500
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return []InboxItem{}
	}
	st := strings.ToLower(strings.TrimSpace(status))
	q := `SELECT id, kind, title, content, why, project, target_path, session_global_id,
		tags_json, status, created_at_ms, updated_at_ms FROM inbox_items`
	var args []any
	if st != "" && st != "all" {
		q += ` WHERE status = ?`
		args = append(args, st)
	}
	q += fmt.Sprintf(` ORDER BY created_at_ms DESC LIMIT %d;`, limit)
	rows, err := s.db.Query(q, args...)
	if err != nil {
		return []InboxItem{}
	}
	defer rows.Close()

	items := []InboxItem{}
	for rows.Next() {
		var it InboxItem
		var tagsJSON string
		if err := rows.Scan(&it.ID, &it.Kind, &it.Title, &it.Content, &it.Why, &it.Project, &it.TargetPath,
			&it.SessionGlobalID, &tagsJSON, &it.Status, &it.CreatedAtMs, &it.UpdatedAtMs); err != nil {
			continue
		}
		it.Tags = decodeStringArray(tagsJSON)
		items = append(items, it)
	}
	for i := range items {
		if items[i].Status == InboxPending {
			items[i].SimilarNotePath, items[i].SimilarNoteTitle = s.findSimilarNoteLocked(items[i].Title)
		}
	}
	return items
}

// UpdateInboxItem updates editable fields of an existing inbox proposal.
func (s *Store) UpdateInboxItem(req InboxUpdateRequest) (InboxItem, error) {
	id := strings.TrimSpace(req.ID)
	if id == "" {
		return InboxItem{}, errors.New("id is required")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return InboxItem{}, errors.New("memory store closed")
	}
	var it InboxItem
	var tagsJSON string
	if err := s.db.QueryRow(`
		SELECT id, kind, title, content, why, project, target_path, session_global_id,
		       tags_json, status, created_at_ms, updated_at_ms
		FROM inbox_items WHERE id = ? LIMIT 1;
	`, id).Scan(&it.ID, &it.Kind, &it.Title, &it.Content, &it.Why, &it.Project, &it.TargetPath,
		&it.SessionGlobalID, &tagsJSON, &it.Status, &it.CreatedAtMs, &it.UpdatedAtMs); err != nil {
		return InboxItem{}, fmt.Errorf("inbox item not found: %s", id)
	}
	it.Tags = decodeStringArray(tagsJSON)

	if req.Kind != nil && strings.TrimSpace(*req.Kind) != "" {
		it.Kind = strings.ToLower(strings.TrimSpace(*req.Kind))
	}
	if req.Title != nil {
		it.Title = strings.TrimSpace(*req.Title)
	}
	if req.Content != nil {
		it.Content = strings.TrimSpace(*req.Content)
	}
	if req.Why != nil {
		it.Why = strings.TrimSpace(*req.Why)
	}
	if req.Project != nil {
		it.Project = strings.TrimSpace(*req.Project)
	}
	if req.TargetPath != nil {
		it.TargetPath = NormalizeRelativePath(strings.TrimSpace(*req.TargetPath))
	}
	if req.Tags != nil {
		clean := make([]string, 0, len(req.Tags))
		for _, t := range req.Tags {
			if c := strings.TrimSpace(t); c != "" {
				clean = append(clean, c)
			}
		}
		it.Tags = clean
	}
	it.UpdatedAtMs = time.Now().UnixMilli()

	if _, err := s.db.Exec(`
		UPDATE inbox_items SET kind = ?, title = ?, content = ?, why = ?, project = ?,
		       target_path = ?, tags_json = ?, updated_at_ms = ?
		WHERE id = ?;
	`, it.Kind, it.Title, it.Content, it.Why, it.Project, it.TargetPath, encodeStringArray(it.Tags), it.UpdatedAtMs, it.ID); err != nil {
		return InboxItem{}, err
	}
	it.SimilarNotePath, it.SimilarNoteTitle = s.findSimilarNoteLocked(it.Title)
	return it, nil
}

// PendingInboxCount returns the number of pending Staging Inbox proposals.
func (s *Store) PendingInboxCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0
	}
	var c int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM inbox_items WHERE status = 'pending';`).Scan(&c)
	return c
}

// UpdateInboxStatus updates an inbox item's status to pending, applied, or discarded.
func (s *Store) UpdateInboxStatus(id, status string) bool {
	st := strings.ToLower(strings.TrimSpace(status))
	if st != InboxPending && st != InboxApplied && st != InboxDiscarded {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return false
	}
	res, err := s.db.Exec(`UPDATE inbox_items SET status = ?, updated_at_ms = ? WHERE id = ?;`, st, time.Now().UnixMilli(), strings.TrimSpace(id))
	if err != nil {
		return false
	}
	n, _ := res.RowsAffected()
	return n > 0
}

// MarkPendingInboxApplied marks all pending proposals as applied and returns the count updated.
func (s *Store) MarkPendingInboxApplied() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0
	}
	res, err := s.db.Exec(`UPDATE inbox_items SET status = 'applied', updated_at_ms = ? WHERE status = 'pending';`, time.Now().UnixMilli())
	if err != nil {
		return 0
	}
	n, _ := res.RowsAffected()
	return int(n)
}

// MarkInboxAppliedIDs marks pending proposals with the given IDs as applied in chunked batches of 400.
func (s *Store) MarkInboxAppliedIDs(ids []string) (int, error) {
	seen := make(map[string]bool, len(ids))
	uniqueIDs := make([]string, 0, len(ids))
	for _, raw := range ids {
		id := strings.TrimSpace(raw)
		if id != "" && !seen[id] {
			seen[id] = true
			uniqueIDs = append(uniqueIDs, id)
		}
	}
	if len(uniqueIDs) == 0 {
		return 0, nil
	}
	now := time.Now().UnixMilli()
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return 0, errors.New("memory store closed")
	}
	total := 0
	const chunkSize = 400
	for offset := 0; offset < len(uniqueIDs); offset += chunkSize {
		end := offset + chunkSize
		if end > len(uniqueIDs) {
			end = len(uniqueIDs)
		}
		chunk := uniqueIDs[offset:end]
		placeholders := strings.TrimSuffix(strings.Repeat("?,", len(chunk)), ",")
		args := make([]any, 0, len(chunk)+1)
		args = append(args, now)
		for _, id := range chunk {
			args = append(args, id)
		}
		res, err := s.db.Exec(
			`UPDATE inbox_items SET status = 'applied', updated_at_ms = ? WHERE status = 'pending' AND id IN (`+placeholders+`);`,
			args...,
		)
		if err != nil {
			return total, err
		}
		n, _ := res.RowsAffected()
		total += int(n)
	}
	return total, nil
}

// UpdateRunRecordCommit patches commit_hash and applied_inbox_count on <dataDir>/runs/<runID>.json.
func (s *Store) UpdateRunRecordCommit(runID, commitHash string, appliedInbox int) error {
	if s.dbPath == "" || s.dbPath == ":memory:" || strings.HasPrefix(s.dbPath, "file:") {
		return errors.New("store has no backing filesystem directory for runs")
	}
	runsDir := filepath.Join(filepath.Dir(s.dbPath), "runs")
	return UpdateRunRecordFileCommit(runsDir, runID, commitHash, appliedInbox)
}

// UpdateRunRecordFileCommit atomically updates commit_hash and applied_inbox_count in <runsDir>/<runID>.json.
func UpdateRunRecordFileCommit(runsDir, runID, commitHash string, appliedInbox int) error {
	trimmedID := strings.TrimSpace(runID)
	if trimmedID == "" || strings.Contains(trimmedID, "/") || strings.Contains(trimmedID, `\`) || strings.Contains(trimmedID, "..") {
		return fmt.Errorf("invalid run id: %q", runID)
	}
	dest := filepath.Join(runsDir, trimmedID+".json")
	raw, err := os.ReadFile(dest)
	if err != nil {
		return err
	}
	var payload map[string]any
	if err := json.Unmarshal(raw, &payload); err != nil {
		return fmt.Errorf("decode run record %s: %w", trimmedID, err)
	}
	if payload == nil {
		payload = map[string]any{}
	}
	payload["commit_hash"] = strings.TrimSpace(commitHash)
	payload["applied_inbox_count"] = appliedInbox
	encoded, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	tmp := dest + ".tmp"
	if err := os.WriteFile(tmp, encoded, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, dest); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// DeleteInboxItem removes an inbox proposal by ID.
func (s *Store) DeleteInboxItem(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return false
	}
	res, err := s.db.Exec(`DELETE FROM inbox_items WHERE id = ?;`, strings.TrimSpace(id))
	if err != nil {
		return false
	}
	n, _ := res.RowsAffected()
	return n > 0
}

// Distilled Session Tracking & Watermark Migration

const distilledMigrationMetaKey = "distilled_sessions_migrated_v1"

// HasDistilledSessionTracking reports whether per-session distillation tracking is active.
func (s *Store) HasDistilledSessionTracking() (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return false, errors.New("memory store closed")
	}
	if s.getMetaLocked(distilledMigrationMetaKey) == "1" {
		return true, nil
	}
	var count int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM distilled_sessions;`).Scan(&count); err != nil {
		return false, err
	}
	return count > 0, nil
}

// EnsureDistilledSessionsMigrated performs the one-time legacy watermark import into distilled_sessions.
func (s *Store) EnsureDistilledSessionsMigrated(sessionStore *store.Store) error {
	s.mu.Lock()
	alreadyMigrated := s.getMetaLocked(distilledMigrationMetaKey) == "1"
	s.mu.Unlock()
	if alreadyMigrated {
		return nil
	}
	cursor := s.LastDailyCursorMs()
	if cursor <= 0 || sessionStore == nil {
		return nil
	}
	legacyEntries, err := sessionStore.AllCalendarEntries(cursor)
	if err != nil {
		return err
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("memory store closed")
	}
	if s.getMetaLocked(distilledMigrationMetaKey) == "1" {
		return nil
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	stmt, err := tx.Prepare(`
		INSERT OR IGNORE INTO distilled_sessions (
			session_global_id, distilled_updated_at_ms, target_date, run_id, distilled_at_ms
		) VALUES (?, ?, ?, ?, ?);
	`)
	if err != nil {
		return err
	}
	defer stmt.Close()

	for _, entry := range legacyEntries {
		dateKey := LocalDateKey(entry.UpdatedAtMs, time.Local)
		if _, err := stmt.Exec(entry.GlobalID, entry.UpdatedAtMs, dateKey, "legacy-watermark", cursor); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(
		`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`,
		distilledMigrationMetaKey, "1",
	); err != nil {
		return err
	}
	return tx.Commit()
}

// DistilledSessionWatermarks returns session_global_id -> distilled_updated_at_ms.
func (s *Store) DistilledSessionWatermarks() (map[string]int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return nil, errors.New("memory store closed")
	}
	return s.distilledSessionWatermarksLocked(), nil
}

func (s *Store) distilledSessionWatermarksLocked() map[string]int64 {
	out := make(map[string]int64)
	if s.db == nil {
		return out
	}
	rows, err := s.db.Query(`SELECT session_global_id, distilled_updated_at_ms FROM distilled_sessions;`)
	if err != nil {
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var gid string
		var ms int64
		if rows.Scan(&gid, &ms) == nil {
			out[gid] = ms
		}
	}
	return out
}

// RecordDistilledSessions records distilled watermarks using MAX(existing, new) semantics.
func (s *Store) RecordDistilledSessions(snapshots []DistilledSessionSnapshot, targetDate, runID string) error {
	nowMs := time.Now().UnixMilli()
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return errors.New("memory store closed")
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	stmt, err := tx.Prepare(`
		INSERT INTO distilled_sessions (
			session_global_id, distilled_updated_at_ms, target_date, run_id, distilled_at_ms
		) VALUES (?, ?, ?, ?, ?)
		ON CONFLICT(session_global_id) DO UPDATE SET
			distilled_updated_at_ms = MAX(distilled_sessions.distilled_updated_at_ms, excluded.distilled_updated_at_ms),
			target_date = excluded.target_date,
			run_id = excluded.run_id,
			distilled_at_ms = excluded.distilled_at_ms;
	`)
	if err != nil {
		return err
	}
	defer stmt.Close()

	for _, snap := range snapshots {
		gid := strings.TrimSpace(snap.GlobalID)
		if gid == "" {
			continue
		}
		if _, err := stmt.Exec(gid, snap.UpdatedAtMs, targetDate, runID, nowMs); err != nil {
			return err
		}
	}
	if _, err := tx.Exec(
		`INSERT INTO memory_meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;`,
		distilledMigrationMetaKey, "1",
	); err != nil {
		return err
	}
	return tx.Commit()
}

type noteReferenceRow struct {
	path    string
	title   string
	sources []string
	body    string
}

func (s *Store) loadNoteReferenceRowsLocked() []noteReferenceRow {
	var rowsOut []noteReferenceRow
	if s.db == nil {
		return rowsOut
	}
	rows, err := s.db.Query(`SELECT path, title, sources_json, body FROM notes;`)
	if err != nil {
		return rowsOut
	}
	defer rows.Close()
	for rows.Next() {
		var r noteReferenceRow
		var sourcesJSON string
		if rows.Scan(&r.path, &r.title, &sourcesJSON, &r.body) == nil {
			r.sources = decodeStringArray(sourcesJSON)
			rowsOut = append(rowsOut, r)
		}
	}
	return rowsOut
}

func isSessionReferencedInNotes(globalID string, noteRows []noteReferenceRow) bool {
	if globalID == "" {
		return false
	}
	for _, r := range noteRows {
		for _, src := range r.sources {
			if src == globalID || strings.Contains(src, globalID) {
				return true
			}
		}
		if strings.Contains(r.body, globalID) {
			return true
		}
	}
	return false
}

func isSessionDistilled(
	globalID string,
	updatedAtMs int64,
	distilledMap map[string]int64,
	isMigrated bool,
	legacyWatermark int64,
	noteRows []noteReferenceRow,
) bool {
	if dMs, ok := distilledMap[globalID]; ok && dMs >= updatedAtMs {
		return true
	}
	if isSessionReferencedInNotes(globalID, noteRows) {
		return true
	}
	if !isMigrated && len(distilledMap) == 0 && legacyWatermark > 0 && updatedAtMs > 0 && updatedAtMs <= legacyWatermark {
		return true
	}
	return false
}

type distillSnapshotState struct {
	isMigrated   bool
	distilledMap map[string]int64
	noteRows     []noteReferenceRow
	lastCursor   int64
}

func (s *Store) loadDistillSnapshotState() distillSnapshotState {
	s.mu.Lock()
	defer s.mu.Unlock()
	watermark, _ := strconv.ParseInt(s.getMetaLocked("last_daily_cursor_ms"), 10, 64)
	return distillSnapshotState{
		isMigrated:   s.getMetaLocked(distilledMigrationMetaKey) == "1",
		distilledMap: s.distilledSessionWatermarksLocked(),
		noteRows:     s.loadNoteReferenceRowsLocked(),
		lastCursor:   watermark,
	}
}

// SessionDistillStates derives per-session distillation state matching Swift priority:
// pending inbox proposals (proposed) take precedence over note/tracked/legacy (distilled).
func (s *Store) SessionDistillStates(sessions []protocol.CanonicalSession) map[string]SessionMemoryLink {
	out := make(map[string]SessionMemoryLink, len(sessions))
	if len(sessions) == 0 {
		return out
	}

	s.mu.Lock()
	watermark, _ := strconv.ParseInt(s.getMetaLocked("last_daily_cursor_ms"), 10, 64)
	pendingInboxBySession := map[string][]string{}
	if s.db != nil {
		rows, err := s.db.Query(`SELECT id, session_global_id FROM inbox_items WHERE status = 'pending' AND session_global_id != '';`)
		if err == nil {
			for rows.Next() {
				var id, sid string
				if rows.Scan(&id, &sid) == nil {
					pendingInboxBySession[sid] = append(pendingInboxBySession[sid], id)
				}
			}
			_ = rows.Close()
		}
	}
	isMigrated := s.getMetaLocked(distilledMigrationMetaKey) == "1"
	distilledMap := s.distilledSessionWatermarksLocked()
	noteRows := s.loadNoteReferenceRowsLocked()
	s.mu.Unlock()

	for _, sess := range sessions {
		gid := sess.GlobalID
		pendingIDs := pendingInboxBySession[gid]
		if pendingIDs == nil {
			pendingIDs = []string{}
		}
		notePaths := []string{}
		noteTitles := []string{}
		seenPaths := map[string]bool{}
		if gid != "" {
			for _, nr := range noteRows {
				matched := false
				for _, src := range nr.sources {
					if src == gid || strings.Contains(src, gid) {
						matched = true
						break
					}
				}
				if !matched && strings.Contains(nr.body, gid) {
					matched = true
				}
				if matched && !seenPaths[nr.path] {
					seenPaths[nr.path] = true
					notePaths = append(notePaths, nr.path)
					noteTitles = append(noteTitles, nr.title)
				}
			}
		}

		dMs, hasTracked := distilledMap[gid]
		trackedDistilled := hasTracked && dMs >= sess.UpdatedAtMs
		legacyDistilled := !isMigrated && len(distilledMap) == 0 && watermark > 0 && sess.UpdatedAtMs > 0 && sess.UpdatedAtMs <= watermark

		status := DistillPending
		switch {
		case len(pendingIDs) > 0:
			status = DistillProposed
		case len(notePaths) > 0 || trackedDistilled || legacyDistilled:
			status = DistillDistilled
		}

		out[gid] = SessionMemoryLink{
			Status:     status,
			InboxIDs:   pendingIDs,
			NotePaths:  notePaths,
			NoteTitles: noteTitles,
		}
	}
	return out
}

// Date & ISO-Week Helpers (local timezone semantics matching Swift)

func resolveLocation(loc *time.Location) *time.Location {
	if loc == nil {
		return time.Local
	}
	return loc
}

// LocalDateKey formats a Unix millisecond timestamp as YYYY-MM-DD in loc.
func LocalDateKey(ms int64, loc *time.Location) string {
	if ms < 0 {
		return "1970-01-01"
	}
	t := time.UnixMilli(ms).In(resolveLocation(loc))
	return fmt.Sprintf("%04d-%02d-%02d", t.Year(), int(t.Month()), t.Day())
}

func localDateKeyFromTime(t time.Time, loc *time.Location) string {
	lt := t.In(resolveLocation(loc))
	return fmt.Sprintf("%04d-%02d-%02d", lt.Year(), int(lt.Month()), lt.Day())
}

// LocalDayBoundsMs returns [startMs, endMs) for a YYYY-MM-DD date in loc.
func LocalDayBoundsMs(dateKey string, loc *time.Location) (startMs, endMs int64, ok bool) {
	parts := strings.Split(strings.TrimSpace(dateKey), "-")
	if len(parts) != 3 {
		return 0, 0, false
	}
	year, errY := strconv.Atoi(parts[0])
	month, errM := strconv.Atoi(parts[1])
	day, errD := strconv.Atoi(parts[2])
	if errY != nil || errM != nil || errD != nil || month < 1 || month > 12 || day < 1 || day > 31 {
		return 0, 0, false
	}
	l := resolveLocation(loc)
	start := time.Date(year, time.Month(month), day, 0, 0, 0, 0, l)
	if start.Year() != year || int(start.Month()) != month || start.Day() != day {
		return 0, 0, false
	}
	end := time.Date(year, time.Month(month), day+1, 0, 0, 0, 0, l)
	return start.UnixMilli(), end.UnixMilli(), true
}

// LocalMonthBoundsMs returns [startMs, endMs) for the given calendar month in loc.
func LocalMonthBoundsMs(year, month int, loc *time.Location) (startMs, endMs int64) {
	if month < 1 || month > 12 {
		return 0, 0
	}
	l := resolveLocation(loc)
	start := time.Date(year, time.Month(month), 1, 0, 0, 0, 0, l)
	end := time.Date(year, time.Month(month)+1, 1, 0, 0, 0, 0, l)
	return start.UnixMilli(), end.UnixMilli()
}

func localMonthDayCount(year, month int, loc *time.Location) int {
	if month < 1 || month > 12 {
		return 0
	}
	l := resolveLocation(loc)
	return time.Date(year, time.Month(month)+1, 0, 0, 0, 0, 0, l).Day()
}

// ISOWeekKey formats t as ISO 8601 week key YYYY-Www.
func ISOWeekKey(t time.Time) string {
	y, w := t.ISOWeek()
	return fmt.Sprintf("%04d-W%02d", y, w)
}

// ISOWeekBounds resolves an ISO 8601 week key (YYYY-Www) into inclusive date keys and [startMs, endMs) in loc.
func ISOWeekBounds(weekKey string, loc *time.Location) (startDate, endDate string, startMs, endMs int64, ok bool) {
	upper := strings.ToUpper(strings.TrimSpace(weekKey))
	parts := strings.Split(upper, "-W")
	if len(parts) != 2 {
		return "", "", 0, 0, false
	}
	year, errY := strconv.Atoi(parts[0])
	week, errW := strconv.Atoi(parts[1])
	if errY != nil || errW != nil || year < 1970 || year > 2200 || week < 1 || week > 53 {
		return "", "", 0, 0, false
	}
	l := resolveLocation(loc)
	// ISO week 1 always contains January 4.
	jan4 := time.Date(year, time.January, 4, 0, 0, 0, 0, l)
	weekday := int(jan4.Weekday())
	if weekday == 0 {
		weekday = 7 // Sunday = 7 in ISO 8601
	}
	week1Monday := time.Date(year, time.January, jan4.Day()-(weekday-1), 0, 0, 0, 0, l)
	monday := time.Date(week1Monday.Year(), week1Monday.Month(), week1Monday.Day()+(week-1)*7, 0, 0, 0, 0, l)
	normalizedKey := fmt.Sprintf("%04d-W%02d", year, week)
	if ISOWeekKey(monday) != normalizedKey {
		return "", "", 0, 0, false
	}
	sunday := time.Date(monday.Year(), monday.Month(), monday.Day()+6, 0, 0, 0, 0, l)
	nextMonday := time.Date(monday.Year(), monday.Month(), monday.Day()+7, 0, 0, 0, 0, l)
	return localDateKeyFromTime(monday, l), localDateKeyFromTime(sunday, l), monday.UnixMilli(), nextMonday.UnixMilli(), true
}

func preferredDailyFilename(dateKey string, cfg Config) string {
	devID := strings.TrimSpace(cfg.DeviceID)
	if devID == "" {
		if h, err := os.Hostname(); err == nil && strings.TrimSpace(h) != "" {
			devID = h
		} else {
			devID = "node"
		}
	}
	if cfg.DeviceRole == DeviceRolePrimary {
		return dateKey + ".md"
	}
	return dateKey + "-" + sanitizeFilenameSegment(devID) + ".md"
}

func isValidDatePrefix(s string) bool {
	if len(s) != 10 || s[4] != '-' || s[7] != '-' {
		return false
	}
	for i := 0; i < 10; i++ {
		if i == 4 || i == 7 {
			continue
		}
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func existingDailyNotePaths(vaultPath, preferredSuffix string) map[string]string {
	result := map[string]string{}
	if strings.TrimSpace(vaultPath) == "" {
		return result
	}
	dailyDir := filepath.Join(vaultPath, "20-Memory", "daily")
	entries, err := os.ReadDir(dailyDir)
	if err != nil {
		return result
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	exactMatch := map[string]bool{}
	for _, e := range entries {
		if e.IsDir() || strings.ToLower(filepath.Ext(e.Name())) != ".md" {
			continue
		}
		name := e.Name()
		stem := strings.TrimSuffix(name, filepath.Ext(name))
		if len(stem) < 10 {
			continue
		}
		dateKey := stem[:10]
		if !isValidDatePrefix(dateKey) {
			continue
		}
		preferred := dateKey + ".md"
		if preferredSuffix != "" {
			preferred = dateKey + preferredSuffix
		}
		relPath := "20-Memory/daily/" + name
		if name == preferred {
			result[dateKey] = relPath
			exactMatch[dateKey] = true
		} else if !exactMatch[dateKey] {
			if _, exists := result[dateKey]; !exists {
				result[dateKey] = relPath
			}
		}
	}
	return result
}

func existingWeeklyNotePaths(vaultPath string) map[string]string {
	result := map[string]string{}
	if strings.TrimSpace(vaultPath) == "" {
		return result
	}
	weeklyDir := filepath.Join(vaultPath, "20-Memory", "weekly")
	entries, err := os.ReadDir(weeklyDir)
	if err != nil {
		return result
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	exactMatch := map[string]bool{}
	for _, e := range entries {
		if e.IsDir() || strings.ToLower(filepath.Ext(e.Name())) != ".md" {
			continue
		}
		name := e.Name()
		stem := strings.TrimSuffix(name, filepath.Ext(name))
		upper := strings.ToUpper(stem)
		parts := strings.Split(upper, "-W")
		if len(parts) < 2 || len(parts[0]) != 4 {
			continue
		}
		year, errY := strconv.Atoi(parts[0])
		if errY != nil {
			continue
		}
		weekDigits := parts[1]
		end := 0
		for end < len(weekDigits) && weekDigits[end] >= '0' && weekDigits[end] <= '9' {
			end++
		}
		if end == 0 {
			continue
		}
		week, errW := strconv.Atoi(weekDigits[:end])
		if errW != nil || week < 1 || week > 53 {
			continue
		}
		normKey := fmt.Sprintf("%04d-W%02d", year, week)
		relPath := "20-Memory/weekly/" + name
		if upper == normKey {
			result[normKey] = relPath
			exactMatch[normKey] = true
		} else if !exactMatch[normKey] {
			if _, exists := result[normKey]; !exists {
				result[normKey] = relPath
			}
		}
	}
	return result
}

// Calendar & Weekly Queries

func summarizeCalendarDay(
	dateKey string,
	entries []store.CalendarEntry,
	dailyNotePath string,
	vaultAvailable bool,
	todayKey string,
	snap distillSnapshotState,
) CalendarDaySummary {
	hasDailyNote := dailyNotePath != ""
	distilledCount := 0
	undistilledCount := 0
	lateSyncedCount := 0
	deviceBreakdown := map[string]int{}
	toolBreakdown := map[string]int{}

	for _, entry := range entries {
		deviceLabel := entry.NodeName
		if deviceLabel == "" {
			deviceLabel = entry.NodeID
		}
		if deviceLabel != "" {
			deviceBreakdown[deviceLabel]++
		}
		if entry.Tool != "" {
			toolBreakdown[strings.ToLower(entry.Tool)]++
		}
		if isSessionDistilled(entry.GlobalID, entry.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows) {
			distilledCount++
		} else {
			undistilledCount++
			if hasDailyNote || (snap.lastCursor > 0 && entry.UpdatedAtMs <= snap.lastCursor) {
				lateSyncedCount++
			}
		}
	}

	state := DayStateEmpty
	switch {
	case len(entries) == 0:
		if hasDailyNote {
			state = DayStateDistilled
		}
	case undistilledCount == 0:
		if vaultAvailable && !hasDailyNote {
			state = DayStateMissingDaily
		} else {
			state = DayStateDistilled
		}
	case distilledCount > 0 || hasDailyNote:
		state = DayStatePartial
	default:
		state = DayStatePending
	}

	return CalendarDaySummary{
		DateKey:             dateKey,
		TotalSessions:       len(entries),
		DistilledSessions:   distilledCount,
		UndistilledSessions: undistilledCount,
		LateSyncedSessions:  lateSyncedCount,
		HasDailyNote:        hasDailyNote,
		DailyNotePath:       dailyNotePath,
		DeviceBreakdown:     deviceBreakdown,
		ToolBreakdown:       toolBreakdown,
		State:               state,
		IsToday:             dateKey == todayKey,
		IsFuture:            dateKey > todayKey,
	}
}

// BuildCalendarMonth computes per-day distillation coverage for the given calendar month.
func (s *Store) BuildCalendarMonth(year, month int, sessionStore *store.Store, vaultPath string, loc *time.Location) (CalendarMonthSummary, error) {
	l := resolveLocation(loc)
	if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
		return CalendarMonthSummary{}, err
	}
	dayCount := localMonthDayCount(year, month, l)
	if dayCount == 0 {
		return CalendarMonthSummary{
			Year:                year,
			Month:               month,
			Days:                []CalendarDaySummary{},
			PendingDayKeys:      []string{},
			MissingDailyDayKeys: []string{},
		}, nil
	}
	startMs, endMs := LocalMonthBoundsMs(year, month, l)
	grouped := map[string][]store.CalendarEntry{}
	if sessionStore != nil {
		entries, err := sessionStore.CalendarEntries(startMs, endMs)
		if err != nil {
			return CalendarMonthSummary{}, err
		}
		for _, entry := range entries {
			if !entry.IsMeaningful() {
				continue
			}
			key := LocalDateKey(entry.UpdatedAtMs, l)
			grouped[key] = append(grouped[key], entry)
		}
	}

	vaultAvailable := strings.TrimSpace(vaultPath) != ""
	dailyPaths := existingDailyNotePaths(vaultPath, "")
	todayKey := localDateKeyFromTime(time.Now(), l)
	snap := s.loadDistillSnapshotState()

	days := make([]CalendarDaySummary, 0, dayCount)
	pendingKeys := []string{}
	missingDailyKeys := []string{}
	totalSessions := 0
	totalUndistilled := 0
	distilledDayCount := 0

	for day := 1; day <= dayCount; day++ {
		dateKey := fmt.Sprintf("%04d-%02d-%02d", year, month, day)
		summary := summarizeCalendarDay(dateKey, grouped[dateKey], dailyPaths[dateKey], vaultAvailable, todayKey, snap)
		totalSessions += summary.TotalSessions
		totalUndistilled += summary.UndistilledSessions
		if summary.State == DayStateDistilled {
			distilledDayCount++
		}
		if !summary.IsFuture && summary.UndistilledSessions > 0 {
			pendingKeys = append(pendingKeys, dateKey)
		}
		if !summary.IsFuture && summary.State == DayStateMissingDaily {
			missingDailyKeys = append(missingDailyKeys, dateKey)
		}
		days = append(days, summary)
	}

	return CalendarMonthSummary{
		Year:                  year,
		Month:                 month,
		Days:                  days,
		PendingDayKeys:        pendingKeys,
		MissingDailyDayKeys:   missingDailyKeys,
		TotalSessionsInMonth:  totalSessions,
		TotalUndistilledInMon: totalUndistilled,
		DistilledDayCount:     distilledDayCount,
	}, nil
}

// RecentBacklogDays returns past days within the last `days` window that still have undistilled sessions.
func (s *Store) RecentBacklogDays(days int, sessionStore *store.Store, vaultPath string, loc *time.Location) ([]CalendarDaySummary, error) {
	if sessionStore == nil || days <= 0 {
		return []CalendarDaySummary{}, nil
	}
	l := resolveLocation(loc)
	if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
		return nil, err
	}
	now := time.Now().In(l)
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, l)
	start := time.Date(today.Year(), today.Month(), today.Day()-days, 0, 0, 0, 0, l)
	entries, err := sessionStore.CalendarEntries(start.UnixMilli(), today.UnixMilli())
	if err != nil {
		return nil, err
	}
	grouped := map[string][]store.CalendarEntry{}
	for _, entry := range entries {
		if !entry.IsMeaningful() {
			continue
		}
		key := LocalDateKey(entry.UpdatedAtMs, l)
		grouped[key] = append(grouped[key], entry)
	}
	if len(grouped) == 0 {
		return []CalendarDaySummary{}, nil
	}

	keys := make([]string, 0, len(grouped))
	for k := range grouped {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	vaultAvailable := strings.TrimSpace(vaultPath) != ""
	dailyPaths := existingDailyNotePaths(vaultPath, "")
	todayKey := localDateKeyFromTime(today, l)
	snap := s.loadDistillSnapshotState()

	out := []CalendarDaySummary{}
	for _, dateKey := range keys {
		if dateKey >= todayKey {
			continue
		}
		summary := summarizeCalendarDay(dateKey, grouped[dateKey], dailyPaths[dateKey], vaultAvailable, todayKey, snap)
		if summary.UndistilledSessions > 0 {
			out = append(out, summary)
		}
	}
	return out, nil
}

// CalendarEntriesForDate returns meaningful sessions on dateKey with per-session distilled flags (newest first).
func (s *Store) CalendarEntriesForDate(dateKey string, sessionStore *store.Store, loc *time.Location) ([]CalendarDaySessionItem, error) {
	if sessionStore == nil {
		return []CalendarDaySessionItem{}, nil
	}
	l := resolveLocation(loc)
	startMs, endMs, ok := LocalDayBoundsMs(dateKey, l)
	if !ok {
		return []CalendarDaySessionItem{}, nil
	}
	if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
		return nil, err
	}
	entries, err := sessionStore.CalendarEntries(startMs, endMs)
	if err != nil {
		return nil, err
	}
	snap := s.loadDistillSnapshotState()
	items := make([]CalendarDaySessionItem, 0, len(entries))
	for _, entry := range entries {
		if !entry.IsMeaningful() {
			continue
		}
		distilled := isSessionDistilled(entry.GlobalID, entry.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows)
		items = append(items, CalendarDaySessionItem{
			Entry:     entry,
			Distilled: distilled,
		})
	}
	sort.Slice(items, func(i, j int) bool {
		if items[i].Entry.UpdatedAtMs != items[j].Entry.UpdatedAtMs {
			return items[i].Entry.UpdatedAtMs > items[j].Entry.UpdatedAtMs
		}
		return items[i].Entry.GlobalID < items[j].Entry.GlobalID
	})
	return items, nil
}

// BuildWeeklySummaries returns ISO-week synthesis summaries for the most recent `weeks` weeks (newest first).
func (s *Store) BuildWeeklySummaries(weeks int, sessionStore *store.Store, vaultPath string, loc *time.Location) ([]WeeklySummary, error) {
	if weeks < 1 {
		weeks = 12
	} else if weeks > 52 {
		weeks = 52
	}
	l := resolveLocation(loc)
	currentKey := ISOWeekKey(time.Now().In(l))
	curStartDate, _, curStartMs, curEndMs, ok := ISOWeekBounds(currentKey, l)
	if !ok {
		return []WeeklySummary{}, nil
	}
	curMonday := time.UnixMilli(curStartMs).In(l)
	_ = curStartDate

	if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
		return nil, err
	}
	dailyPaths := existingDailyNotePaths(vaultPath, "")
	weeklyPaths := existingWeeklyNotePaths(vaultPath)

	type weekSpec struct {
		key      string
		startKey string
		endKey   string
		startMs  int64
		endMs    int64
	}
	specs := make([]weekSpec, 0, weeks)
	for offset := 0; offset < weeks; offset++ {
		monday := time.Date(curMonday.Year(), curMonday.Month(), curMonday.Day()-offset*7, 0, 0, 0, 0, l)
		key := ISOWeekKey(monday)
		sDate, eDate, sMs, eMs, wok := ISOWeekBounds(key, l)
		if !wok {
			continue
		}
		specs = append(specs, weekSpec{key: key, startKey: sDate, endKey: eDate, startMs: sMs, endMs: eMs})
	}
	if len(specs) == 0 {
		return []WeeklySummary{}, nil
	}
	oldestStartMs := specs[len(specs)-1].startMs

	entriesByWeek := map[string][]store.CalendarEntry{}
	if sessionStore != nil {
		entries, err := sessionStore.CalendarEntries(oldestStartMs, curEndMs)
		if err != nil {
			return nil, err
		}
		for _, entry := range entries {
			if !entry.IsMeaningful() {
				continue
			}
			wk := ISOWeekKey(time.UnixMilli(entry.UpdatedAtMs).In(l))
			entriesByWeek[wk] = append(entriesByWeek[wk], entry)
		}
	}

	snap := s.loadDistillSnapshotState()
	sortedDailyKeys := make([]string, 0, len(dailyPaths))
	for k := range dailyPaths {
		sortedDailyKeys = append(sortedDailyKeys, k)
	}
	sort.Strings(sortedDailyKeys)

	out := make([]WeeklySummary, 0, len(specs))
	for _, spec := range specs {
		matchingDaily := []string{}
		for _, dk := range sortedDailyKeys {
			if dk >= spec.startKey && dk <= spec.endKey {
				matchingDaily = append(matchingDaily, dailyPaths[dk])
			}
		}
		wEntries := entriesByWeek[spec.key]
		undistilled := 0
		for _, entry := range wEntries {
			if !isSessionDistilled(entry.GlobalID, entry.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows) {
				undistilled++
			}
		}
		weeklyPath := weeklyPaths[spec.key]
		hasWeekly := weeklyPath != ""
		state := WeekStateEmpty
		switch {
		case hasWeekly:
			state = WeekStateCompleted
		case len(matchingDaily) > 0:
			state = WeekStateReady
		case len(wEntries) > 0:
			state = WeekStateSessionsOnly
		}
		out = append(out, WeeklySummary{
			WeekKey:             spec.key,
			StartDateKey:        spec.startKey,
			EndDateKey:          spec.endKey,
			DailyNoteCount:      len(matchingDaily),
			DailyNotePaths:      matchingDaily,
			TotalSessions:       len(wEntries),
			UndistilledSessions: undistilled,
			HasWeeklyNote:       hasWeekly,
			WeeklyNotePath:      weeklyPath,
			State:               state,
			IsCurrentWeek:       spec.key == currentKey,
		})
	}
	return out, nil
}

// Daily & Weekly Bundles

// CountUndistilledSessionsTracked counts meaningful undistilled sessions using distilled_sessions + note references
// when sinceCursorMs is nil, or sessions changed after *sinceCursorMs when specified.
func (s *Store) CountUndistilledSessionsTracked(sessionStore *store.Store, sinceCursorMs *int64) (int, error) {
	if sessionStore == nil {
		return 0, nil
	}
	if sinceCursorMs != nil {
		sessions, _, _, err := sessionStore.ChangedSessions(*sinceCursorMs, 500, true, "", "")
		if err != nil {
			return 0, err
		}
		count := 0
		for _, sess := range sessions {
			if isMeaningfulSession(sess) {
				count++
			}
		}
		return count, nil
	}
	if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
		return 0, err
	}
	entries, err := sessionStore.AllCalendarEntries(math.MaxInt64)
	if err != nil {
		return 0, err
	}
	if len(entries) == 0 {
		return 0, nil
	}
	snap := s.loadDistillSnapshotState()
	count := 0
	for _, entry := range entries {
		if !entry.IsMeaningful() {
			continue
		}
		if !isSessionDistilled(entry.GlobalID, entry.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows) {
			count++
		}
	}
	return count, nil
}

// CountUndistilledSessions counts meaningful undistilled sessions (delegates to CountUndistilledSessionsTracked).
func (s *Store) CountUndistilledSessions(sessionStore *store.Store, sinceCursorMs *int64) int {
	n, err := s.CountUndistilledSessionsTracked(sessionStore, sinceCursorMs)
	if err != nil {
		return 0
	}
	return n
}

// DistilledSnapshotsFromBundle extracts session watermark snapshots from a DailyBundle.
func DistilledSnapshotsFromBundle(bundle DailyBundle) []DistilledSessionSnapshot {
	out := make([]DistilledSessionSnapshot, 0, len(bundle.Sessions))
	for _, s := range bundle.Sessions {
		if s.GlobalID != "" {
			out = append(out, DistilledSessionSnapshot{
				GlobalID:    s.GlobalID,
				UpdatedAtMs: s.UpdatedAtMs,
			})
		}
	}
	return out
}

func canonicalToDigestItem(sess protocol.CanonicalSession) SessionDigestItem {
	firstUser := sess.Title
	if len(sess.Turns) > 0 && strings.TrimSpace(sess.Turns[0].UserText) != "" {
		firstUser = sess.Turns[0].UserText
	}
	tc := sess.TurnCount
	if len(sess.Turns) > tc {
		tc = len(sess.Turns)
	}
	models := sess.Models
	if models == nil {
		models = []string{}
	}
	return SessionDigestItem{
		GlobalID:        sess.GlobalID,
		NodeID:          sess.NodeID,
		NodeName:        sess.NodeName,
		Tool:            sess.Tool,
		ViaOrchestrator: sess.ViaOrchestrator,
		ProjectName:     sess.ProjectName,
		ProjectPath:     sess.ProjectPath,
		Title:           sess.Title,
		TurnCount:       tc,
		UpdatedAtMs:     sess.UpdatedAtMs,
		Models:          models,
		Snippet:         store.PreviewText(firstUser, 160),
	}
}

func matchesProjectFilter(projectName, projectPath, filter string) bool {
	if filter == "" {
		return true
	}
	f := strings.ToLower(strings.TrimSpace(filter))
	return strings.Contains(strings.ToLower(projectName), f) || strings.Contains(strings.ToLower(projectPath), f)
}

// BuildDailyBundleWithOptions builds a daily distillation bundle using cfg.VaultPath and opts.
func (s *Store) BuildDailyBundleWithOptions(sessionStore *store.Store, cfg config.MemoryConfig, opts DailyBundleOptions) (DailyBundle, error) {
	bundle, _, err := s.BuildDailyBundleForDate(cfg.VaultPath, cfg, sessionStore, opts, false)
	return bundle, err
}

// BuildDailyBundleForDate collects deterministic daily distillation inputs and session snapshots for commit tracking.
func (s *Store) BuildDailyBundleForDate(
	vaultPath string,
	cfg Config,
	sessionStore *store.Store,
	opts DailyBundleOptions,
	includeAlreadyDistilled bool,
) (DailyBundle, []DistilledSessionSnapshot, error) {
	maxSessions := opts.Limit
	if maxSessions <= 0 {
		maxSessions = 50
	} else if maxSessions > 200 {
		maxSessions = 200
	}
	nowMs := time.Now().UnixMilli()
	todayStr := localDateKeyFromTime(time.Now(), time.Local)
	normalizedTarget := strings.TrimSpace(opts.TargetDate)
	targetStartMs, targetEndMs, isTargetedDate := LocalDayBoundsMs(normalizedTarget, time.Local)
	activeTargetDate := todayStr
	if isTargetedDate {
		activeTargetDate = normalizedTarget
	}

	devID := strings.TrimSpace(cfg.DeviceID)
	if devID == "" {
		if h, err := os.Hostname(); err == nil && strings.TrimSpace(h) != "" {
			devID = h
		} else {
			devID = "node"
		}
	}
	dailyPath := "20-Memory/daily/" + preferredDailyFilename(activeTargetDate, cfg)
	_, statErr := os.Stat(filepath.Join(vaultPath, filepath.FromSlash(dailyPath)))
	dailyNoteExists := statErr == nil

	resolvedSince := s.LastDailyCursorMs()
	if opts.SinceCursorMs != nil {
		resolvedSince = *opts.SinceCursorMs
	} else if opts.Days != nil && *opts.Days > 0 {
		resolvedSince = nowMs - int64(*opts.Days)*86_400_000
	} else if resolvedSince <= 0 {
		resolvedSince = nowMs - 86_400_000
	}

	nextCursor := resolvedSince
	digestItems := []SessionDigestItem{}
	totalUndistilledForScope := 0
	allPending := s.ListInbox(InboxPending, 200)
	scopedPending := allPending
	projectFilter := strings.TrimSpace(opts.ProjectFilter)

	if sessionStore != nil {
		switch {
		case isTargetedDate:
			if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
				return DailyBundle{}, nil, err
			}
			snap := s.loadDistillSnapshotState()
			dayEntries, err := sessionStore.CalendarEntries(targetStartMs, targetEndMs)
			if err != nil {
				return DailyBundle{}, nil, err
			}
			meaningfulDay := make([]store.CalendarEntry, 0, len(dayEntries))
			for _, e := range dayEntries {
				if e.IsMeaningful() && matchesProjectFilter(e.ProjectName, "", projectFilter) {
					meaningfulDay = append(meaningfulDay, e)
				}
			}
			candidates := make([]store.CalendarEntry, 0, len(meaningfulDay))
			for _, e := range meaningfulDay {
				if includeAlreadyDistilled || !isSessionDistilled(e.GlobalID, e.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows) {
					candidates = append(candidates, e)
				}
			}
			totalUndistilledForScope = len(candidates)
			limit := maxSessions
			if limit > len(candidates) {
				limit = len(candidates)
			}
			selectedIDs := make([]string, 0, limit)
			for i := 0; i < limit; i++ {
				selectedIDs = append(selectedIDs, candidates[i].GlobalID)
			}
			hydrated, err := sessionStore.SessionsByGlobalIDs(selectedIDs, true)
			if err != nil {
				return DailyBundle{}, nil, err
			}
			for _, sess := range hydrated {
				if !isMeaningfulSession(sess) || !matchesProjectFilter(sess.ProjectName, sess.ProjectPath, projectFilter) {
					continue
				}
				if sess.UpdatedAtMs > nextCursor {
					nextCursor = sess.UpdatedAtMs
				}
				digestItems = append(digestItems, canonicalToDigestItem(sess))
			}
			if activeTargetDate != todayStr {
				dayIDSet := make(map[string]bool, len(meaningfulDay))
				for _, e := range meaningfulDay {
					dayIDSet[e.GlobalID] = true
				}
				scopedPending = []InboxItem{}
				for _, it := range allPending {
					if (it.SessionGlobalID != "" && dayIDSet[it.SessionGlobalID]) || LocalDateKey(it.CreatedAtMs, time.Local) == activeTargetDate {
						scopedPending = append(scopedPending, it)
					}
				}
			}

		case opts.SinceCursorMs != nil || opts.Days != nil:
			limit := maxSessions * 2
			if limit > 500 {
				limit = 500
			}
			changed, _, _, err := sessionStore.ChangedSessions(resolvedSince, limit, true, "", "")
			if err != nil {
				return DailyBundle{}, nil, err
			}
			meaningful := make([]protocol.CanonicalSession, 0, len(changed))
			for _, sess := range changed {
				if isMeaningfulSession(sess) && matchesProjectFilter(sess.ProjectName, sess.ProjectPath, projectFilter) {
					meaningful = append(meaningful, sess)
				}
			}
			totalUndistilledForScope = len(meaningful)
			for _, sess := range meaningful {
				if sess.UpdatedAtMs > nextCursor {
					nextCursor = sess.UpdatedAtMs
				}
				digestItems = append(digestItems, canonicalToDigestItem(sess))
				if len(digestItems) >= maxSessions {
					break
				}
			}

		default:
			if err := s.EnsureDistilledSessionsMigrated(sessionStore); err != nil {
				return DailyBundle{}, nil, err
			}
			snap := s.loadDistillSnapshotState()
			allEntries, err := sessionStore.AllCalendarEntries(math.MaxInt64)
			if err != nil {
				return DailyBundle{}, nil, err
			}
			undistilled := make([]store.CalendarEntry, 0, len(allEntries))
			for _, e := range allEntries {
				if !e.IsMeaningful() || !matchesProjectFilter(e.ProjectName, "", projectFilter) {
					continue
				}
				if !isSessionDistilled(e.GlobalID, e.UpdatedAtMs, snap.distilledMap, snap.isMigrated, snap.lastCursor, snap.noteRows) {
					undistilled = append(undistilled, e)
				}
			}
			totalUndistilledForScope = len(undistilled)
			limit := maxSessions
			if limit > len(undistilled) {
				limit = len(undistilled)
			}
			selectedIDs := make([]string, 0, limit)
			for i := 0; i < limit; i++ {
				selectedIDs = append(selectedIDs, undistilled[i].GlobalID)
			}
			hydrated, err := sessionStore.SessionsByGlobalIDs(selectedIDs, true)
			if err != nil {
				return DailyBundle{}, nil, err
			}
			for _, sess := range hydrated {
				if !isMeaningfulSession(sess) || !matchesProjectFilter(sess.ProjectName, sess.ProjectPath, projectFilter) {
					continue
				}
				if sess.UpdatedAtMs > nextCursor {
					nextCursor = sess.UpdatedAtMs
				}
				digestItems = append(digestItems, canonicalToDigestItem(sess))
			}
		}
	}
	sort.Slice(digestItems, func(i, j int) bool { return digestItems[i].UpdatedAtMs > digestItems[j].UpdatedAtMs })

	lint := s.RunLint(vaultPath, cfg.HotMaxLines)

	existsStr := "no"
	if dailyNoteExists {
		existsStr = "yes"
	}
	var md []string
	md = append(md, fmt.Sprintf("# Daily Distillation Bundle (%s)", activeTargetDate), "")
	md = append(md, fmt.Sprintf("- Vault: `%s`", vaultPath))
	md = append(md, fmt.Sprintf("- Device role: `%s` (target: `%s`)", cfg.DeviceRole, dailyPath))
	md = append(md, fmt.Sprintf("- Target date: `%s` (existing daily note: `%s`)", activeTargetDate, existsStr))
	md = append(md, fmt.Sprintf("- Session cursor: `%d` -> `%d`", resolvedSince, nextCursor))
	md = append(md, fmt.Sprintf("- hot.md lines: `%d/%d`", lint.HotLineCount, cfg.HotMaxLines))
	md = append(md, fmt.Sprintf("- Lint health: `%s` (%d issue(s))", lint.HealthLevel, len(lint.Issues)), "")
	if dailyNoteExists {
		md = append(md, "## Incremental Merge Notice", "")
		md = append(md, fmt.Sprintf("`%s` already exists. Append or merge these newly synced or updated sessions into the existing daily note without deleting or overwriting previous sections.", dailyPath), "")
	} else if isTargetedDate && includeAlreadyDistilled {
		md = append(md, "## Missing Daily Note Backfill", "")
		md = append(md, fmt.Sprintf("`%s` is missing even though sessions on `%s` were previously marked distilled. Create `%s` from all meaningful sessions listed below.", dailyPath, activeTargetDate, dailyPath), "")
	}
	if totalUndistilledForScope > len(digestItems) {
		md = append(md, fmt.Sprintf("> Batch notice: This bundle includes %d of %d undistilled session(s) for this scope. Remaining sessions stay marked pending for subsequent runs.", len(digestItems), totalUndistilledForScope), "")
	}
	md = append(md, fmt.Sprintf("## Sessions (%d)", len(digestItems)))
	if len(digestItems) == 0 {
		md = append(md, "- (no new meaningful sessions)")
	} else {
		for _, it := range digestItems {
			proj := it.ProjectName
			if proj == "" {
				proj = "general"
			}
			md = append(md, fmt.Sprintf("- `%s` [%s / %s] (%d turns): **%s** — %s", it.GlobalID, it.Tool, proj, it.TurnCount, it.Title, it.Snippet))
		}
	}
	md = append(md, "", fmt.Sprintf("## Pending Staging Inbox (%d)", len(scopedPending)))
	if len(scopedPending) == 0 {
		md = append(md, "- (empty)")
	} else {
		for _, it := range scopedPending {
			ref := ""
			if it.SessionGlobalID != "" {
				ref = fmt.Sprintf(" (session: `%s`)", it.SessionGlobalID)
			}
			why := ""
			if it.Why != "" {
				why = " | why: " + it.Why
			}
			md = append(md, fmt.Sprintf("- [%s] **%s**%s: %s%s", it.Kind, it.Title, ref, it.Content, why))
		}
	}
	md = append(md, "", fmt.Sprintf("## Unprocessed 00-Raw/ (%d)", len(lint.UnprocessedRaw)))
	if len(lint.UnprocessedRaw) == 0 {
		md = append(md, "- (none)")
	} else {
		for _, r := range lint.UnprocessedRaw {
			md = append(md, fmt.Sprintf("- `%s`", r))
		}
	}
	md = append(md, "", fmt.Sprintf("## Deterministic Lint Issues (%d)", len(lint.Issues)))
	if len(lint.Issues) == 0 {
		md = append(md, "- (clean)")
	} else {
		limit := len(lint.Issues)
		if limit > 40 {
			limit = 40
		}
		for _, iss := range lint.Issues[:limit] {
			md = append(md, fmt.Sprintf("- [%s] `%s` — %s", iss.Severity, iss.Path, iss.Message))
		}
	}

	bundle := DailyBundle{
		OK:                       true,
		VaultPath:                vaultPath,
		DeviceRole:               cfg.DeviceRole,
		DeviceID:                 devID,
		SinceCursorMs:            resolvedSince,
		NextCursorMs:             nextCursor,
		SessionCount:             len(digestItems),
		Sessions:                 digestItems,
		InboxItems:               scopedPending,
		UnprocessedRaw:           lint.UnprocessedRaw,
		LintSummary:              lint,
		HotLineCount:             lint.HotLineCount,
		HotMaxLines:              cfg.HotMaxLines,
		SuggestedDailyPath:       dailyPath,
		MarkdownBrief:            strings.Join(md, "\n"),
		TargetDate:               activeTargetDate,
		DailyNoteExists:          dailyNoteExists,
		TotalUndistilledForScope: totalUndistilledForScope,
	}
	return bundle, DistilledSnapshotsFromBundle(bundle), nil
}

// BuildDailyBundle collects deterministic incremental distillation inputs (legacy signature).
func (s *Store) BuildDailyBundle(
	vaultPath string,
	cfg Config,
	sessionStore *store.Store,
	sinceCursorMs *int64,
	days *int,
	maxSessions int,
) DailyBundle {
	bundle, _, _ := s.BuildDailyBundleForDate(vaultPath, cfg, sessionStore, DailyBundleOptions{
		SinceCursorMs: sinceCursorMs,
		Days:          days,
		Limit:         maxSessions,
	}, false)
	return bundle
}

// BuildWeeklyBundleWithOptions collects deterministic synthesis material for a rolling window or specific ISO week.
func (s *Store) BuildWeeklyBundleWithOptions(sessionStore *store.Store, cfg config.MemoryConfig, opts WeeklyBundleOptions) (WeeklyBundle, error) {
	return s.buildWeeklyBundleInternal(cfg.VaultPath, cfg, sessionStore, opts, time.Local)
}

func (s *Store) buildWeeklyBundleInternal(
	vaultPath string,
	cfg Config,
	sessionStore *store.Store,
	opts WeeklyBundleOptions,
	loc *time.Location,
) (WeeklyBundle, error) {
	l := resolveLocation(loc)
	safeDays := opts.Days
	if safeDays < 1 {
		safeDays = 7
	} else if safeDays > 31 {
		safeDays = 31
	}
	now := time.Now().In(l)
	currentWeekKey := ISOWeekKey(now)
	trimmedWeek := strings.TrimSpace(opts.TargetWeek)
	var startKey, endKey, activeWeekKey string
	var rangeStartMs, rangeEndMs int64
	hasTargetWeek := false
	if trimmedWeek != "" {
		if sd, ed, sm, em, ok := ISOWeekBounds(trimmedWeek, l); ok {
			hasTargetWeek = true
			activeWeekKey = strings.ToUpper(trimmedWeek)
			if len(activeWeekKey) == 6 && strings.Contains(activeWeekKey, "-W") {
				parts := strings.Split(activeWeekKey, "-W")
				if len(parts) == 2 {
					if w, err := strconv.Atoi(parts[1]); err == nil {
						activeWeekKey = fmt.Sprintf("%s-W%02d", parts[0], w)
					}
				}
			}
			startKey = sd
			endKey = ed
			rangeStartMs = sm
			rangeEndMs = em
		}
	}
	if !hasTargetWeek {
		today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, l)
		cutoff := time.Date(today.Year(), today.Month(), today.Day()-safeDays, 0, 0, 0, 0, l)
		tomorrow := time.Date(today.Year(), today.Month(), today.Day()+1, 0, 0, 0, 0, l)
		activeWeekKey = currentWeekKey
		startKey = localDateKeyFromTime(cutoff, l)
		endKey = localDateKeyFromTime(today, l)
		rangeStartMs = cutoff.UnixMilli()
		rangeEndMs = tomorrow.UnixMilli()
	}

	dailyDir := filepath.Join(vaultPath, "20-Memory", "daily")
	dailyNotes := []ContextSection{}
	coveredDateKeys := map[string]bool{}
	if entries, err := os.ReadDir(dailyDir); err == nil {
		sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
		for _, e := range entries {
			if e.IsDir() || strings.ToLower(filepath.Ext(e.Name())) != ".md" {
				continue
			}
			stem := strings.TrimSuffix(e.Name(), filepath.Ext(e.Name()))
			datePrefix := stem
			if len(datePrefix) > 10 {
				datePrefix = datePrefix[:10]
			}
			matchesRange := datePrefix >= startKey
			if hasTargetWeek {
				matchesRange = datePrefix >= startKey && datePrefix <= endKey
			}
			if matchesRange {
				if raw, rerr := os.ReadFile(filepath.Join(dailyDir, e.Name())); rerr == nil {
					coveredDateKeys[datePrefix] = true
					body := ParseFrontmatter(string(raw)).Body
					runes := []rune(body)
					trunc := len(runes) > 4000
					if trunc {
						body = string(runes[:4000]) + "\n... [truncated]"
					}
					dailyNotes = append(dailyNotes, ContextSection{
						Path:      "20-Memory/daily/" + e.Name(),
						Title:     stem,
						Content:   body,
						CharCount: len([]rune(body)),
						Truncated: trunc,
					})
				}
			}
		}
	}

	weeklyPaths := existingWeeklyNotePaths(vaultPath)
	suggestedWeeklyPath := weeklyPaths[activeWeekKey]
	if suggestedWeeklyPath == "" {
		suggestedWeeklyPath = fmt.Sprintf("20-Memory/weekly/%s.md", activeWeekKey)
	}
	_, wStatErr := os.Stat(filepath.Join(vaultPath, filepath.FromSlash(suggestedWeeklyPath)))
	weeklyNoteExists := wStatErr == nil

	fallbackSessions := []SessionDigestItem{}
	if (hasTargetWeek || len(dailyNotes) == 0) && sessionStore != nil {
		entries, err := sessionStore.CalendarEntries(rangeStartMs, rangeEndMs)
		if err != nil {
			return WeeklyBundle{}, err
		}
		selectedIDs := make([]string, 0, 40)
		for _, entry := range entries {
			if !entry.IsMeaningful() {
				continue
			}
			dKey := LocalDateKey(entry.UpdatedAtMs, l)
			if coveredDateKeys[dKey] {
				continue
			}
			selectedIDs = append(selectedIDs, entry.GlobalID)
			if len(selectedIDs) >= 40 {
				break
			}
		}
		if len(selectedIDs) > 0 {
			hydrated, err := sessionStore.SessionsByGlobalIDs(selectedIDs, true)
			if err != nil {
				return WeeklyBundle{}, err
			}
			for _, sess := range hydrated {
				if !isMeaningfulSession(sess) {
					continue
				}
				fallbackSessions = append(fallbackSessions, canonicalToDigestItem(sess))
			}
			sort.Slice(fallbackSessions, func(i, j int) bool { return fallbackSessions[i].UpdatedAtMs > fallbackSessions[j].UpdatedAtMs })
		}
	}

	seedIdeas := []string{}
	if raw, err := os.ReadFile(filepath.Join(vaultPath, "20-Memory", "ideas.md")); err == nil {
		for _, line := range strings.Split(string(raw), "\n") {
			if strings.Contains(line, "#idea/seed") {
				seedIdeas = append(seedIdeas, strings.TrimSpace(line))
			}
		}
	}

	recentLogLines := []string{}
	if raw, err := os.ReadFile(filepath.Join(vaultPath, "log.md")); err == nil {
		var nonEmpty []string
		for _, line := range strings.Split(string(raw), "\n") {
			if strings.TrimSpace(line) != "" {
				nonEmpty = append(nonEmpty, line)
			}
		}
		if len(nonEmpty) > 40 {
			recentLogLines = nonEmpty[len(nonEmpty)-40:]
		} else if len(nonEmpty) > 0 {
			recentLogLines = nonEmpty
		}
	}

	pending := s.ListInbox(InboxPending, 200)
	lint := s.RunLint(vaultPath, cfg.HotMaxLines)

	wExistsStr := "no"
	if weeklyNoteExists {
		wExistsStr = "yes"
	}
	var md []string
	if hasTargetWeek {
		md = append(md, fmt.Sprintf("# Weekly Synthesis Bundle (%s: %s ~ %s)", activeWeekKey, startKey, endKey), "")
	} else {
		md = append(md, fmt.Sprintf("# Weekly Synthesis Bundle (last %d days)", safeDays), "")
	}
	md = append(md, fmt.Sprintf("- Target weekly note: `%s` (exists: `%s`)", suggestedWeeklyPath, wExistsStr))
	md = append(md, fmt.Sprintf("- Date range: `%s` ~ `%s`", startKey, endKey))
	md = append(md, fmt.Sprintf("- Daily notes: `%d`", len(dailyNotes)))
	if len(fallbackSessions) > 0 {
		md = append(md, fmt.Sprintf("- Sessions without Daily notes (fallback): `%d`", len(fallbackSessions)))
	}
	md = append(md, fmt.Sprintf("- Seed ideas (`#idea/seed`): `%d`", len(seedIdeas)))
	md = append(md, fmt.Sprintf("- Pending inbox: `%d`", len(pending)))
	md = append(md, fmt.Sprintf("- Lint health: `%s` (%d issue(s))", lint.HealthLevel, len(lint.Issues)), "")
	if weeklyNoteExists {
		md = append(md, "## Incremental Update Notice", "")
		md = append(md, fmt.Sprintf("`%s` already exists. Merge and refine insights without deleting existing validated conclusions.", suggestedWeeklyPath), "")
	}
	md = append(md, "## Daily Notes")
	if len(dailyNotes) == 0 {
		md = append(md, "- (no daily notes found for this period)")
	} else {
		for _, n := range dailyNotes {
			md = append(md, fmt.Sprintf("### %s (`%s`)", n.Title, n.Path), n.Content, "")
		}
	}
	if len(fallbackSessions) > 0 {
		md = append(md, "", fmt.Sprintf("## Sessions Without Daily Notes (%d)", len(fallbackSessions)))
		for _, it := range fallbackSessions {
			proj := it.ProjectName
			if proj == "" {
				proj = "general"
			}
			md = append(md, fmt.Sprintf("- `%s` [%s / %s] (%d turns): **%s** — %s", it.GlobalID, it.Tool, proj, it.TurnCount, it.Title, it.Snippet))
		}
		md = append(md, "")
	}
	if len(seedIdeas) > 0 {
		md = append(md, "## Seed Ideas")
		md = append(md, seedIdeas...)
		md = append(md, "")
	}
	if len(recentLogLines) > 0 {
		md = append(md, "## Recent Log Entries")
		md = append(md, recentLogLines...)
	}

	return WeeklyBundle{
		OK:                  true,
		VaultPath:           vaultPath,
		Days:                safeDays,
		DailyNotes:          dailyNotes,
		SeedIdeas:           seedIdeas,
		RecentLogLines:      recentLogLines,
		InboxItems:          pending,
		LintReport:          lint,
		MarkdownBrief:       strings.Join(md, "\n"),
		TargetWeek:          activeWeekKey,
		StartDate:           startKey,
		EndDate:             endKey,
		SuggestedWeeklyPath: suggestedWeeklyPath,
		WeeklyNoteExists:    weeklyNoteExists,
		FallbackSessions:    fallbackSessions,
	}, nil
}

// BuildWeeklyBundle collects deterministic synthesis material across the past days (legacy signature).
func (s *Store) BuildWeeklyBundle(vaultPath string, cfg Config, days int) WeeklyBundle {
	bundle, _ := s.buildWeeklyBundleInternal(vaultPath, cfg, nil, WeeklyBundleOptions{Days: days}, time.Local)
	return bundle
}

// RunLint executes VaultEngine.RunLint using the currently indexed notes and links.
func (s *Store) RunLint(vaultPath string, hotMaxLines int) LintReport {
	notes := s.AllNotes(true)
	bySource, incoming := s.AllLinksBySource()
	return RunLint(vaultPath, notes, bySource, incoming, hotMaxLines)
}

// Internal helpers

func (s *Store) fetchLinkCountsLocked() (incoming map[string]int, outgoing map[string]int) {
	incoming = map[string]int{}
	outgoing = map[string]int{}
	if s.db == nil {
		return incoming, outgoing
	}
	if rows, err := s.db.Query(`SELECT source_path, COUNT(*) FROM note_links GROUP BY source_path;`); err == nil {
		for rows.Next() {
			var p string
			var c int
			if rows.Scan(&p, &c) == nil {
				outgoing[p] = c
			}
		}
		_ = rows.Close()
	}
	if rows, err := s.db.Query(`SELECT resolved_path, COUNT(*) FROM note_links WHERE exists_flag = 1 AND resolved_path IS NOT NULL GROUP BY resolved_path;`); err == nil {
		for rows.Next() {
			var p string
			var c int
			if rows.Scan(&p, &c) == nil {
				incoming[p] = c
			}
		}
		_ = rows.Close()
	}
	return incoming, outgoing
}

type rowScanner interface {
	Scan(dest ...any) error
}

func scanNoteRow(rs rowScanner, query string, includeBody bool, incoming, outgoing map[string]int) (NoteRecord, error) {
	var n NoteRecord
	var tagsJSON, aliasesJSON, sourcesJSON, body string
	var reviewed int
	if err := rs.Scan(
		&n.Path, &n.Title, &n.Layer, &n.NoteType, &tagsJSON, &aliasesJSON, &n.Confidence,
		&reviewed, &n.Created, &n.Updated, &sourcesJSON, &n.LineCount, &n.MtimeMs, &n.SizeBytes, &body,
	); err != nil {
		return n, err
	}
	n.Tags = decodeStringArray(tagsJSON)
	n.Aliases = decodeStringArray(aliasesJSON)
	n.Sources = decodeStringArray(sourcesJSON)
	n.Reviewed = reviewed != 0
	n.Snippet = makeSnippet(body, query, n.Title)
	n.IncomingLinkCount = incoming[n.Path]
	n.OutgoingLinkCount = outgoing[n.Path]
	if includeBody {
		n.Body = body
	}
	return n, nil
}

func makeSnippet(body, query, fallbackTitle string) string {
	compact := strings.Join(strings.Fields(body), " ")
	if compact == "" {
		return fallbackTitle
	}
	if query != "" {
		lowCompact := strings.ToLower(compact)
		lowQuery := strings.ToLower(query)
		if idx := strings.Index(lowCompact, lowQuery); idx >= 0 {
			runePos := len([]rune(lowCompact[:idx]))
			runes := []rune(compact)
			start := runePos - 40
			if start < 0 {
				start = 0
			}
			end := runePos + len([]rune(query)) + 100
			if end > len(runes) {
				end = len(runes)
			}
			prefix, suffix := "", ""
			if start > 0 {
				prefix = "..."
			}
			if end < len(runes) {
				suffix = "..."
			}
			return prefix + strings.TrimSpace(string(runes[start:end])) + suffix
		}
	}
	return store.PreviewText(compact, 160)
}

func isMeaningfulSession(s protocol.CanonicalSession) bool {
	tc := s.TurnCount
	if len(s.Turns) > tc {
		tc = len(s.Turns)
	}
	if tc < 1 {
		return false
	}
	if len(s.Turns) > 0 {
		totalChars := 0
		for _, t := range s.Turns {
			totalChars += len([]rune(t.UserText)) + len([]rune(t.AssistantText))
		}
		if totalChars < 40 {
			return false
		}
	}
	return true
}

func sanitizeFilenameSegment(raw string) string {
	var b strings.Builder
	for _, r := range raw {
		if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '-' || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteByte('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

func encodeStringArray(vals []string) string {
	if vals == nil {
		return "[]"
	}
	b, err := json.Marshal(vals)
	if err != nil {
		return "[]"
	}
	return string(b)
}

func decodeStringArray(raw string) []string {
	if raw == "" || raw == "[]" {
		return []string{}
	}
	var out []string
	if err := json.Unmarshal([]byte(raw), &out); err != nil || out == nil {
		return []string{}
	}
	return out
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func newID() string {
	var buf [16]byte
	_, _ = rand.Read(buf[:])
	buf[6] = (buf[6] & 0x0f) | 0x40
	buf[8] = (buf[8] & 0x3f) | 0x80
	h := hex.EncodeToString(buf[:])
	return fmt.Sprintf("%s-%s-%s-%s-%s", h[0:8], h[8:12], h[12:16], h[16:20], h[20:32])
}
