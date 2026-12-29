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
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
	_ "modernc.org/sqlite"
)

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
		for _, stmt := range []string{`DELETE FROM notes;`, `DELETE FROM notes_fts;`, `DELETE FROM note_links;`} {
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

// SearchNotes executes FTS5 (CJK bigram + prefix) search with structured & smart filters.
func (s *Store) SearchNotes(filter SearchFilter) SearchResponse {
	trimmed := strings.TrimSpace(filter.Query)
	limit := filter.Limit
	if limit <= 0 {
		limit = 20
	} else if limit > 500 {
		limit = 500
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db == nil {
		return SearchResponse{OK: true, Query: trimmed, Items: []NoteRecord{}}
	}

	inc, out := s.fetchLinkCountsLocked()
	var conds []string
	var args []any

	useLike := trimmed != "" && store.ContainsSingleCharCJKToken(trimmed)
	ftsQuery := ""
	if trimmed != "" {
		ftsQuery = store.BuildFTSMatchQuery(trimmed)
	}
	useFTS := trimmed != "" && !useLike && ftsQuery != ""

	join := ""
	if useFTS {
		join = " JOIN notes_fts f ON f.path = n.path"
		conds = append(conds, "notes_fts MATCH ?")
		args = append(args, ftsQuery)
	} else if trimmed != "" {
		pat := "%" + store.EscapeLikePattern(trimmed) + "%"
		conds = append(conds, `(n.title LIKE ? ESCAPE '\' OR n.path LIKE ? ESCAPE '\' OR n.body LIKE ? ESCAPE '\' OR n.aliases_json LIKE ? ESCAPE '\' OR n.tags_json LIKE ? ESCAPE '\')`)
		args = append(args, pat, pat, pat, pat, pat)
	}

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

	where := ""
	if len(conds) > 0 {
		where = " WHERE " + strings.Join(conds, " AND ")
	}
	order := " ORDER BY n.mtime_ms DESC, n.path ASC"
	if useFTS {
		order = " ORDER BY bm25(notes_fts) ASC, n.mtime_ms DESC"
	}

	var total int
	countSQL := "SELECT COUNT(*) FROM notes n" + join + where + ";"
	_ = s.db.QueryRow(countSQL, args...).Scan(&total)

	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
		FROM notes n` + join + where + order + fmt.Sprintf(" LIMIT %d;", limit)
	rows, err := s.db.Query(querySQL, args...)
	if err != nil {
		return SearchResponse{OK: true, Query: trimmed, TotalMatched: 0, Items: []NoteRecord{}}
	}
	defer rows.Close()

	items := []NoteRecord{}
	for rows.Next() {
		if n, err := scanNoteRow(rows, trimmed, false, inc, out); err == nil {
			items = append(items, n)
		}
	}
	return SearchResponse{OK: true, Query: trimmed, TotalMatched: total, Items: items}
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
	if trimmed == "" || s.db == nil {
		return "", ""
	}
	// Strip noisy punctuation and take up to first 6 meaningful tokens for OR similarity query.
	ftsQ := buildSimilarTitleFTSQuery(trimmed)
	if ftsQ == "" {
		return "", ""
	}
	row := s.db.QueryRow(`
		SELECT n.path, n.title
		FROM notes n
		JOIN notes_fts f ON f.path = n.path
		WHERE notes_fts MATCH ? AND n.layer IN ('wiki', 'memory')
		ORDER BY bm25(notes_fts) ASC
		LIMIT 1;
	`, ftsQ)
	var p, t string
	if err := row.Scan(&p, &t); err != nil {
		return "", ""
	}
	return p, t
}

func buildSimilarTitleFTSQuery(title string) string {
	var parts []string
	seen := map[string]bool{}
	for _, tok := range strings.Fields(store.TokenizeForFTS(title)) {
		clean := strings.TrimSpace(tok)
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
		esc := strings.ReplaceAll(clean, `"`, `""`)
		parts = append(parts, `"`+esc+`"`)
		if len(parts) >= 6 {
			break
		}
	}
	if len(parts) == 0 {
		return ""
	}
	return strings.Join(parts, " OR ")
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

// SessionDistillStates derives per-session distillation state from inbox items, note sources, and watermark.
func (s *Store) SessionDistillStates(sessions []protocol.CanonicalSession) map[string]SessionMemoryLink {
	out := make(map[string]SessionMemoryLink, len(sessions))
	if len(sessions) == 0 {
		return out
	}

	cursor := s.LastDailyCursorMs()

	s.mu.Lock()
	inboxBySession := map[string][]InboxItem{}
	if s.db != nil {
		rows, err := s.db.Query(`SELECT id, status, session_global_id FROM inbox_items WHERE session_global_id != '';`)
		if err == nil {
			for rows.Next() {
				var it InboxItem
				if rows.Scan(&it.ID, &it.Status, &it.SessionGlobalID) == nil {
					inboxBySession[it.SessionGlobalID] = append(inboxBySession[it.SessionGlobalID], it)
				}
			}
			_ = rows.Close()
		}
	}

	type noteRef struct {
		path    string
		title   string
		sources string
		body    string
	}
	var noteRefs []noteRef
	if s.db != nil {
		rows, err := s.db.Query(`SELECT path, title, sources_json, body FROM notes;`)
		if err == nil {
			for rows.Next() {
				var nr noteRef
				if rows.Scan(&nr.path, &nr.title, &nr.sources, &nr.body) == nil {
					noteRefs = append(noteRefs, nr)
				}
			}
			_ = rows.Close()
		}
	}
	s.mu.Unlock()

	for _, sess := range sessions {
		gid := sess.GlobalID
		link := SessionMemoryLink{
			Status:     DistillPending,
			InboxIDs:   []string{},
			NotePaths:  []string{},
			NoteTitles: []string{},
		}
		hasApplied := false
		hasPending := false
		for _, it := range inboxBySession[gid] {
			link.InboxIDs = append(link.InboxIDs, it.ID)
			switch it.Status {
			case InboxApplied:
				hasApplied = true
			case InboxPending:
				hasPending = true
			}
		}
		for _, nr := range noteRefs {
			if gid != "" && (strings.Contains(nr.sources, gid) || strings.Contains(nr.body, gid)) {
				link.NotePaths = append(link.NotePaths, nr.path)
				link.NoteTitles = append(link.NoteTitles, nr.title)
			}
		}
		switch {
		case len(link.NotePaths) > 0 || hasApplied || (cursor > 0 && sess.UpdatedAtMs > 0 && sess.UpdatedAtMs <= cursor):
			link.Status = DistillDistilled
		case hasPending:
			link.Status = DistillProposed
		default:
			link.Status = DistillPending
		}
		out[gid] = link
	}
	return out
}

// Daily & Weekly Bundles

// CountUndistilledSessions counts meaningful sessions updated after sinceCursorMs.
func (s *Store) CountUndistilledSessions(sessionStore *store.Store, sinceCursorMs *int64) int {
	if sessionStore == nil {
		return 0
	}
	cursor := s.LastDailyCursorMs()
	if sinceCursorMs != nil {
		cursor = *sinceCursorMs
	}
	sessions, _, _, err := sessionStore.ChangedSessions(cursor, 500, true, "", "")
	if err != nil {
		return 0
	}
	count := 0
	for _, sess := range sessions {
		if isMeaningfulSession(sess) {
			count++
		}
	}
	return count
}

// BuildDailyBundle collects deterministic incremental distillation inputs.
func (s *Store) BuildDailyBundle(
	vaultPath string,
	cfg Config,
	sessionStore *store.Store,
	sinceCursorMs *int64,
	days *int,
	maxSessions int,
) DailyBundle {
	if maxSessions <= 0 {
		maxSessions = 50
	} else if maxSessions > 200 {
		maxSessions = 200
	}
	nowMs := time.Now().UnixMilli()
	resolvedSince := s.LastDailyCursorMs()
	if sinceCursorMs != nil {
		resolvedSince = *sinceCursorMs
	} else if days != nil && *days > 0 {
		resolvedSince = nowMs - int64(*days)*86_400_000
	} else if resolvedSince <= 0 {
		resolvedSince = nowMs - 86_400_000
	}

	nextCursor := resolvedSince
	digestItems := []SessionDigestItem{}
	if sessionStore != nil {
		limit := maxSessions * 2
		if limit > 500 {
			limit = 500
		}
		changed, _, _, err := sessionStore.ChangedSessions(resolvedSince, limit, true, "", "")
		if err == nil {
			for _, sess := range changed {
				if sess.UpdatedAtMs > nextCursor {
					nextCursor = sess.UpdatedAtMs
				}
				if !isMeaningfulSession(sess) {
					continue
				}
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
				digestItems = append(digestItems, SessionDigestItem{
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
				})
				if len(digestItems) >= maxSessions {
					break
				}
			}
		}
	}
	sort.Slice(digestItems, func(i, j int) bool { return digestItems[i].UpdatedAtMs > digestItems[j].UpdatedAtMs })

	pending := s.ListInbox(InboxPending, 200)
	lint := s.RunLint(vaultPath, cfg.HotMaxLines)
	todayStr := time.Now().Format("2006-01-02")
	devID := strings.TrimSpace(cfg.DeviceID)
	if devID == "" {
		if h, err := os.Hostname(); err == nil {
			devID = h
		} else {
			devID = "node"
		}
	}
	dailyPath := fmt.Sprintf("20-Memory/daily/%s.md", todayStr)
	if cfg.DeviceRole != DeviceRolePrimary {
		dailyPath = fmt.Sprintf("20-Memory/daily/%s-%s.md", todayStr, sanitizeFilenameSegment(devID))
	}

	var md []string
	md = append(md, fmt.Sprintf("# Daily Distillation Bundle (%s)", todayStr), "")
	md = append(md, fmt.Sprintf("- Vault: `%s`", vaultPath))
	md = append(md, fmt.Sprintf("- Device role: `%s` (target: `%s`)", cfg.DeviceRole, dailyPath))
	md = append(md, fmt.Sprintf("- Session cursor: `%d` -> `%d`", resolvedSince, nextCursor))
	md = append(md, fmt.Sprintf("- hot.md lines: `%d/%d`", lint.HotLineCount, cfg.HotMaxLines))
	md = append(md, fmt.Sprintf("- Lint health: `%s` (%d issue(s))", lint.HealthLevel, len(lint.Issues)), "")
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
	md = append(md, "", fmt.Sprintf("## Pending Staging Inbox (%d)", len(pending)))
	if len(pending) == 0 {
		md = append(md, "- (empty)")
	} else {
		for _, it := range pending {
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

	return DailyBundle{
		OK:                 true,
		VaultPath:          vaultPath,
		DeviceRole:         cfg.DeviceRole,
		DeviceID:           devID,
		SinceCursorMs:      resolvedSince,
		NextCursorMs:       nextCursor,
		SessionCount:       len(digestItems),
		Sessions:           digestItems,
		InboxItems:         pending,
		UnprocessedRaw:     lint.UnprocessedRaw,
		LintSummary:        lint,
		HotLineCount:       lint.HotLineCount,
		HotMaxLines:        cfg.HotMaxLines,
		SuggestedDailyPath: dailyPath,
		MarkdownBrief:      strings.Join(md, "\n"),
	}
}

// BuildWeeklyBundle collects deterministic synthesis material across the past days.
func (s *Store) BuildWeeklyBundle(vaultPath string, cfg Config, days int) WeeklyBundle {
	if days < 1 {
		days = 7
	} else if days > 31 {
		days = 31
	}
	cutoffStr := time.Now().AddDate(0, 0, -days).Format("2006-01-02")
	dailyDir := filepath.Join(vaultPath, "20-Memory", "daily")
	dailyNotes := []ContextSection{}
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
			if datePrefix >= cutoffStr {
				if raw, rerr := os.ReadFile(filepath.Join(dailyDir, e.Name())); rerr == nil {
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

	var md []string
	md = append(md, fmt.Sprintf("# Weekly Synthesis Bundle (last %d days)", days), "")
	md = append(md, fmt.Sprintf("- Daily notes: `%d`", len(dailyNotes)))
	md = append(md, fmt.Sprintf("- Seed ideas (`#idea/seed`): `%d`", len(seedIdeas)))
	md = append(md, fmt.Sprintf("- Pending inbox: `%d`", len(pending)))
	md = append(md, fmt.Sprintf("- Lint health: `%s` (%d issue(s))", lint.HealthLevel, len(lint.Issues)), "")
	md = append(md, "## Daily Notes")
	for _, n := range dailyNotes {
		md = append(md, fmt.Sprintf("### %s (`%s`)", n.Title, n.Path), n.Content, "")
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
		OK:             true,
		VaultPath:      vaultPath,
		Days:           days,
		DailyNotes:     dailyNotes,
		SeedIdeas:      seedIdeas,
		RecentLogLines: recentLogLines,
		InboxItems:     pending,
		LintReport:     lint,
		MarkdownBrief:  strings.Join(md, "\n"),
	}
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
