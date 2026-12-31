// SPDX-License-Identifier: MIT
package memory

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
	_ "modernc.org/sqlite"
)

func TestTokenizeForMemoryFTS(t *testing.T) {
	cases := []struct {
		name string
		in   string
		want string
	}{
		{
			name: "camelCase acronym",
			in:   "AIMemoryVaultEngine",
			want: "AIMemoryVaultEngine ai memory vault engine",
		},
		{
			name: "snake_case with digit token",
			in:   "shunsync_v2_key",
			want: "shunsync_v2_key shunsync v2 key",
		},
		{
			name: "hyphen separator unchanged",
			in:   "prism-memory",
			want: "prism memory",
		},
		{
			name: "drop single-letter non-digit fragments",
			in:   "a_b_v2",
			want: "a_b_v2 v2",
		},
		{
			name: "dedup lowercase subwords",
			in:   "foo_bar_foo",
			want: "foo_bar_foo foo bar",
		},
		{
			name: "mixed camelCase and acronym",
			in:   "getHTTPResponse",
			want: "getHTTPResponse get http response",
		},
		{
			name: "simple lowercase word no duplicate",
			in:   "memory",
			want: "memory",
		},
		{
			name: "CJK bigram plus code identifier",
			in:   "中文检索 AIMemoryVault",
			want: "中文 文检 检索 AIMemoryVault ai memory vault",
		},
		{
			name: "single CJK rune",
			in:   "检",
			want: "检",
		},
		{
			name: "empty",
			in:   "",
			want: "",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := store.TokenizeForMemoryFTS(tc.in); got != tc.want {
				t.Fatalf("TokenizeForMemoryFTS(%q)\n got: %q\nwant: %q", tc.in, got, tc.want)
			}
		})
	}

	// Ensure original TokenizeForFTS remains unchanged.
	if got := store.TokenizeForFTS("AIMemoryVaultEngine"); got != "AIMemoryVaultEngine" {
		t.Fatalf("TokenizeForFTS should remain unchanged, got %q", got)
	}
	if got := store.TokenizeForFTS("shunsync_v2_key"); got != "shunsync_v2_key" {
		t.Fatalf("TokenizeForFTS should remain unchanged, got %q", got)
	}
}

func TestChunkMarkdownNoteLineNumbersAndFences(t *testing.T) {
	raw := "---\r\n" + // line 1
		"type: concept\r\n" + // line 2
		"tags: [go]\r\n" + // line 3
		"---\r\n" + // line 4
		"\r\n" + // line 5
		"# Root Title ###\r\n" + // line 6
		"\r\n" + // line 7 (skipped heading-only before H2)
		"## C#\r\n" + // line 8
		"Intro text.\r\n" + // line 9
		"```go\r\n" + // line 10
		"# not a heading\r\n" + // line 11
		"func foo() {}\r\n" + // line 12
		"```\r\n" + // line 13
		"~~~md\r" + // line 14 (CR ending)
		"## also not a heading\r" + // line 15
		"~~~~\r" + // line 16 (longer closing fence)
		"##### level 5 stays body\r\n" + // line 17
		"### Deep Section\r\n" + // line 18
		"Deep line.\r\n" // line 19

	body, fmLines := SplitFrontmatterLines(raw)
	if fmLines != 4 {
		t.Fatalf("expected fmLines=4, got %d (body=%q)", fmLines, body)
	}

	chunks := ChunkMarkdownNote(`10-Wiki\Concepts\Demo.md`, raw, -1)
	if len(chunks) != 2 {
		t.Fatalf("expected 2 chunks (heading-only H1 skipped), got %d: %+v", len(chunks), chunks)
	}

	c0 := chunks[0]
	if c0.ChunkID != "10-Wiki/Concepts/Demo.md#0" || c0.Ordinal != 0 {
		t.Fatalf("unexpected c0 id/ordinal: %+v", c0)
	}
	if c0.HeadingPath != "Root Title > C#" {
		t.Fatalf("expected heading_path 'Root Title > C#', got %q", c0.HeadingPath)
	}
	if c0.StartLine != 8 || c0.EndLine != 17 {
		t.Fatalf("expected c0 lines 8..17, got %d..%d (content=%q)", c0.StartLine, c0.EndLine, c0.Content)
	}
	if !strings.Contains(c0.Content, "# not a heading") || !strings.Contains(c0.Content, "## also not a heading") {
		t.Fatalf("expected fenced code block lines preserved in c0: %q", c0.Content)
	}
	if c0.CharCount != len([]rune(c0.Content)) {
		t.Fatalf("char_count mismatch: got %d want %d", c0.CharCount, len([]rune(c0.Content)))
	}

	c1 := chunks[1]
	if c1.Ordinal != 1 || c1.HeadingPath != "Root Title > C# > Deep Section" {
		t.Fatalf("unexpected c1: %+v", c1)
	}
	if c1.StartLine != 18 || c1.EndLine != 19 {
		t.Fatalf("expected c1 lines 18..19, got %d..%d", c1.StartLine, c1.EndLine)
	}
}

func TestChunkMarkdownNoteEmptyAndTrailingHeading(t *testing.T) {
	// Completely empty body.
	cEmpty := ChunkMarkdownNote("empty.md", "", 0)
	if len(cEmpty) != 1 || cEmpty[0].Ordinal != 0 || cEmpty[0].Content != "" || cEmpty[0].StartLine != 1 || cEmpty[0].EndLine != 1 {
		t.Fatalf("unexpected empty chunk: %+v", cEmpty)
	}

	// Frontmatter only with blank lines.
	rawFMOnly := "---\ntype: note\n---\n\n   \n"
	cFM := ChunkMarkdownNote("fm.md", rawFMOnly, -1)
	if len(cFM) != 1 || cFM[0].Content != "" || cFM[0].StartLine != 5 || cFM[0].EndLine != 5 {
		t.Fatalf("unexpected frontmatter-only chunk: %+v", cFM)
	}

	// Trailing heading-only section at EOF is emitted (not followed by another heading).
	cTrail := ChunkMarkdownNote("trail.md", "# Only Heading\n", 0)
	if len(cTrail) != 1 || cTrail[0].HeadingPath != "Only Heading" || cTrail[0].StartLine != 1 || cTrail[0].EndLine != 1 {
		t.Fatalf("unexpected trailing heading chunk: %+v", cTrail)
	}

	// Sibling and higher-level empty headings are preserved (only skip when next.level > current.level).
	siblingMD := "## Empty A\n\n## Section B\nBody B.\n\n# New Root\nRoot body.\n"
	cSib := ChunkMarkdownNote("sibling.md", siblingMD, 0)
	if len(cSib) != 3 {
		t.Fatalf("expected 3 chunks (Empty A preserved before sibling H2), got %d: %+v", len(cSib), cSib)
	}
	if cSib[0].HeadingPath != "Empty A" || cSib[0].StartLine != 1 || cSib[0].EndLine != 1 || cSib[0].Content != "## Empty A" {
		t.Fatalf("unexpected Empty A chunk: %+v", cSib[0])
	}
	if cSib[1].HeadingPath != "Section B" || cSib[1].StartLine != 3 || cSib[1].EndLine != 4 {
		t.Fatalf("unexpected Section B chunk: %+v", cSib[1])
	}
	if cSib[2].HeadingPath != "New Root" || cSib[2].StartLine != 6 || cSib[2].EndLine != 7 {
		t.Fatalf("unexpected New Root chunk: %+v", cSib[2])
	}
}

func TestChunkMarkdownNoteSplittingAndOverlap(t *testing.T) {
	// 1. Normal lines exceeding maxChars=1000 overlap previous last non-empty natural line.
	var sb strings.Builder
	sb.WriteString("# Long\n")
	for i := 0; i < 6; i++ {
		sb.WriteString(strings.Repeat("中", 200))
		sb.WriteString("\n")
	}
	chunks := ChunkMarkdownNote("long.md", sb.String(), 0)
	if len(chunks) < 2 {
		t.Fatalf("expected multi-chunk split, got %d", len(chunks))
	}
	for _, ch := range chunks {
		if ch.CharCount > 1000 {
			t.Fatalf("chunk exceeded 1000 runes: %d (id=%s)", ch.CharCount, ch.ChunkID)
		}
		if ch.CharCount != len([]rune(ch.Content)) {
			t.Fatalf("char_count mismatch for %s", ch.ChunkID)
		}
	}
	prevLines := strings.Split(chunks[0].Content, "\n")
	lastPrev := prevLines[len(prevLines)-1]
	if !strings.HasPrefix(chunks[1].Content, lastPrev+"\n") {
		t.Fatalf("expected overlap of last non-empty natural line %q at start of chunk[1]", lastPrev)
	}

	// 2. Single line >= 800 runes should NOT overlap into next chunk.
	longLine := strings.Repeat("a", 850)
	nextLine := strings.Repeat("b", 300)
	chunksNoOv := ChunkMarkdownNote("noov.md", "# NoOv\n"+longLine+"\n"+nextLine+"\n", 0)
	if len(chunksNoOv) < 2 {
		t.Fatalf("expected at least 2 chunks, got %d", len(chunksNoOv))
	}
	for _, ch := range chunksNoOv[1:] {
		if strings.Contains(ch.Content, longLine) {
			t.Fatalf("expected >=800-rune line not to overlap into subsequent chunk")
		}
	}

	// 3. Keep fenced code block <= 1000 runes intact when it overflows current chunk.
	prefix := strings.Repeat("p", 500)
	codeBody := "```txt\n" + strings.Repeat("c", 600) + "\n```"
	chunksKeepFence := ChunkMarkdownNote("fence.md", "# Fence\n"+prefix+"\n"+codeBody+"\n", 0)
	if len(chunksKeepFence) != 2 {
		t.Fatalf("expected intact fence pushed to chunk 2, got %d: %+v", len(chunksKeepFence), chunksKeepFence)
	}
	if !strings.Contains(chunksKeepFence[1].Content, codeBody) {
		t.Fatalf("expected full code block intact in chunk[1], got %q", chunksKeepFence[1].Content)
	}

	// 4. Oversized code block > 1000 runes splits by line and packs heading with fence start (2 chunks, no micro-chunk).
	var bigCode strings.Builder
	bigCode.WriteString("# BigCode\n```go\n")
	for i := 0; i < 40; i++ {
		bigCode.WriteString("var line = \"" + strings.Repeat("x", 30) + "\"\n")
	}
	bigCode.WriteString("```\n")
	chunksBig := ChunkMarkdownNote("bigcode.md", bigCode.String(), 0)
	if len(chunksBig) != 2 {
		t.Fatalf("expected oversized code block to pack into exactly 2 chunks without heading micro-chunk, got %d: %+v", len(chunksBig), chunksBig)
	}
	if !strings.HasPrefix(chunksBig[0].Content, "# BigCode\n```go\n") {
		t.Fatalf("expected heading packed with opening fence in chunk[0], got %q", chunksBig[0].Content)
	}
	if strings.Contains(chunksBig[1].Content, "# BigCode") {
		t.Fatalf("expected heading not duplicated in chunk[1], got %q", chunksBig[1].Content)
	}
	for _, ch := range chunksBig {
		if ch.CharCount > 1000 {
			t.Fatalf("oversized code chunk exceeded 1000 runes: %d", ch.CharCount)
		}
	}
}

func TestSchemaV2AutoMigration(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "legacy-memory.sqlite")

	// Create a legacy v1 schema without note_chunks / index_schema_version.
	rawDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open sqlite: %v", err)
	}
	if _, err := rawDB.Exec(`
		CREATE TABLE memory_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
		CREATE TABLE notes (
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
		INSERT INTO notes (path, title, layer, note_type, tags_json, aliases_json, line_count, mtime_ms, size_bytes, body)
		VALUES (
			'10-Wiki/Concepts/Legacy.md',
			'Legacy AIMemoryVaultEngine',
			'wiki',
			'concept',
			'["migration"]',
			'["shunsync_v2_key"]',
			7,
			1700000000000,
			128,
			'# Heading One' || char(10) || char(10) || 'Migrated 中文内容 body line.'
		);
	`); err != nil {
		_ = rawDB.Close()
		t.Fatalf("seed legacy db: %v", err)
	}
	_ = rawDB.Close()

	ms, err := OpenStore(dbPath)
	if err != nil {
		t.Fatalf("OpenStore migration failed: %v", err)
	}
	defer ms.Close()

	if ver := ms.GetMeta("index_schema_version"); ver != "2" {
		t.Fatalf("expected index_schema_version=2, got %q", ver)
	}

	// Verify code subword search works immediately on migrated data.
	sr := ms.SearchNotes(SearchFilter{Query: "vault"})
	if sr.Hops != 1 || sr.Mode != "notes" {
		t.Fatalf("expected Hops=1 Mode=notes, got Hops=%d Mode=%q", sr.Hops, sr.Mode)
	}
	if sr.TotalMatched != 1 || sr.Items[0].Path != "10-Wiki/Concepts/Legacy.md" {
		t.Fatalf("expected migrated code subword hit, got %+v", sr)
	}
	if len(sr.Items[0].MatchedChunks) != 1 {
		t.Fatalf("expected 1 matched chunk, got %+v", sr.Items[0].MatchedChunks)
	}
	mc := sr.Items[0].MatchedChunks[0]
	if mc.Hop != 1 {
		t.Fatalf("expected MatchedChunk.Hop=1, got %d", mc.Hop)
	}
	// fmOffset = 7 - 3 = 4, so body lines 1..3 map to 5..7.
	if mc.StartLine != 5 || mc.EndLine != 7 {
		t.Fatalf("expected migrated chunk lines 5..7, got %d..%d", mc.StartLine, mc.EndLine)
	}
	if !strings.HasPrefix(sr.Items[0].Snippet, "[Heading One · L5-L7] ") {
		t.Fatalf("unexpected snippet prefix: %q", sr.Items[0].Snippet)
	}
	if strings.HasPrefix(mc.Snippet, "[Heading One") {
		t.Fatalf("expected pure excerpt in MatchedChunk.Snippet without location prefix, got %q", mc.Snippet)
	}
	if mc.Score <= 0 {
		t.Fatalf("expected positive score (-bm25), got %f", mc.Score)
	}

	// Verify single-char CJK LIKE fallback also populates Hops=1, Mode=notes, Hop=1.
	srLike := ms.SearchNotes(SearchFilter{Query: "中"})
	if srLike.Hops != 1 || srLike.Mode != "notes" || srLike.TotalMatched != 1 {
		t.Fatalf("unexpected single-char CJK LIKE response: %+v", srLike)
	}
	if len(srLike.Items[0].MatchedChunks) != 1 || srLike.Items[0].MatchedChunks[0].Hop != 1 {
		t.Fatalf("expected LIKE matched chunk with Hop=1, got %+v", srLike.Items[0].MatchedChunks)
	}

	// Verify fts5vocab is populated and queryable.
	var termCount int
	if err := ms.db.QueryRow(`SELECT COUNT(*) FROM note_chunks_vocab WHERE term = 'v2';`).Scan(&termCount); err != nil {
		t.Fatalf("query note_chunks_vocab failed: %v", err)
	}
	if termCount < 1 {
		t.Fatalf("expected 'v2' token in note_chunks_vocab")
	}

	// Tampering version back to "1" triggers migration before SearchNotes.
	ms.SetMeta("index_schema_version", "1")
	sr2 := ms.SearchNotes(SearchFilter{Query: "shunsync"})
	if sr2.TotalMatched != 1 || ms.GetMeta("index_schema_version") != "2" {
		t.Fatalf("expected lazy re-migration on search, ver=%q sr=%+v", ms.GetMeta("index_schema_version"), sr2)
	}
}

func TestSearchNotesWeightedBM25AggregationAndReindexSync(t *testing.T) {
	vault := t.TempDir()
	dataDir := t.TempDir()

	writeFile(t, vault, "10-Wiki/title.md", "# QuantumBridge\n\nGeneral overview.\n")
	writeFile(t, vault, "10-Wiki/heading.md", "# Other Note\n\n## QuantumBridge\n\nSome text.\n")
	writeFile(t, vault, "10-Wiki/meta.md", "---\ntags: [QuantumBridge]\n---\n# Plain Note\n\nSome text.\n")
	writeFile(t, vault, "10-Wiki/body.md", "# Another Note\n\nMentions QuantumBridge once in the body.\n")
	writeFile(t, vault, "10-Wiki/multi.md", "# Multi\n\n## Sec1\nAlpha targetword\n\n## Sec2\nBeta targetword\n\n## Sec3\nGamma targetword\n\n## Sec4\nDelta targetword\n")

	ms, err := OpenStore(filepath.Join(dataDir, "mem.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()

	if _, err := ms.ReindexVault(vault, false); err != nil {
		t.Fatalf("ReindexVault: %v", err)
	}

	// Weighted BM25 order: title (10) > heading_path (6) > meta_tokens (4) > body (1).
	sr := ms.SearchNotes(SearchFilter{Query: "QuantumBridge"})
	if sr.TotalMatched != 4 || len(sr.Items) != 4 {
		t.Fatalf("expected 4 matches, got %+v", sr)
	}
	gotOrder := []string{sr.Items[0].Path, sr.Items[1].Path, sr.Items[2].Path, sr.Items[3].Path}
	wantOrder := []string{"10-Wiki/title.md", "10-Wiki/heading.md", "10-Wiki/meta.md", "10-Wiki/body.md"}
	for i := range wantOrder {
		if gotOrder[i] != wantOrder[i] {
			t.Fatalf("unexpected BM25 weighted ranking: got=%v want=%v (scores: %.4f %.4f %.4f %.4f)",
				gotOrder, wantOrder,
				sr.Items[0].MatchedChunks[0].Score,
				sr.Items[1].MatchedChunks[0].Score,
				sr.Items[2].MatchedChunks[0].Score,
				sr.Items[3].MatchedChunks[0].Score,
			)
		}
		if sr.Items[i].MatchedChunks[0].Score <= 0 {
			t.Fatalf("expected positive score for %s, got %f", gotOrder[i], sr.Items[i].MatchedChunks[0].Score)
		}
	}

	// Multi-chunk aggregation caps matched_chunks at Top 3.
	srMulti := ms.SearchNotes(SearchFilter{Query: "targetword"})
	if srMulti.TotalMatched != 1 || len(srMulti.Items) != 1 {
		t.Fatalf("expected 1 aggregated note, got %+v", srMulti)
	}
	if len(srMulti.Items[0].MatchedChunks) != 3 {
		t.Fatalf("expected top 3 matched_chunks, got %d: %+v", len(srMulti.Items[0].MatchedChunks), srMulti.Items[0].MatchedChunks)
	}
	if !strings.HasPrefix(srMulti.Items[0].Snippet, "[Multi > ") {
		t.Fatalf("expected heading_path snippet prefix, got %q", srMulti.Items[0].Snippet)
	}

	// Update + delete sync cleans up stale chunks and FTS rows.
	writeFile(t, vault, "10-Wiki/multi.md", "# Multi\n\nReplaced content without keyword.\n")
	if _, err := ms.ReindexVault(vault, true); err != nil {
		t.Fatalf("ReindexVault update: %v", err)
	}
	if after := ms.SearchNotes(SearchFilter{Query: "targetword"}); after.TotalMatched != 0 {
		t.Fatalf("expected 0 hits after update, got %+v", after)
	}

	// Delete file incrementally.
	if err := os.Remove(filepath.Join(vault, "10-Wiki/body.md")); err != nil {
		t.Fatalf("remove file: %v", err)
	}
	if _, err := ms.ReindexVault(vault, false); err != nil {
		t.Fatalf("ReindexVault delete: %v", err)
	}
	var chunkCount int
	if err := ms.db.QueryRow(`SELECT COUNT(*) FROM note_chunks WHERE path = '10-Wiki/body.md';`).Scan(&chunkCount); err != nil {
		t.Fatalf("count deleted chunks: %v", err)
	}
	if chunkCount != 0 {
		t.Fatalf("expected 0 chunks after delete, got %d", chunkCount)
	}
	if afterDel := ms.SearchNotes(SearchFilter{Query: "QuantumBridge"}); afterDel.TotalMatched != 3 {
		t.Fatalf("expected 3 hits after delete, got %+v", afterDel)
	}
}

func TestSAG2GoldenVectors(t *testing.T) {
	fixturePath := filepath.Join("..", "..", "..", "..", "scripts", "fixtures", "memory-sag2-vectors.json")
	data, err := os.ReadFile(fixturePath)
	if err != nil {
		t.Fatalf("read golden fixture %s: %v", fixturePath, err)
	}
	var fixture struct {
		ChunkingCases []struct {
			ID                       string `json:"id"`
			Path                     string `json:"path"`
			FrontmatterOffset        int    `json:"frontmatter_offset"`
			ExpectedFrontmatterLines int    `json:"expected_frontmatter_lines"`
			RawMarkdown              string `json:"raw_markdown"`
			ExpectedChunks           []struct {
				ChunkID     string `json:"chunk_id"`
				Ordinal     int    `json:"ordinal"`
				HeadingPath string `json:"heading_path"`
				StartLine   int    `json:"start_line"`
				EndLine     int    `json:"end_line"`
				CharCount   int    `json:"char_count"`
				Content     string `json:"content"`
			} `json:"expected_chunks"`
		} `json:"chunking_cases"`
		TokenizationCases []struct {
			ID       string `json:"id"`
			Input    string `json:"input"`
			Expected string `json:"expected"`
		} `json:"tokenization_cases"`
	}
	if err := json.Unmarshal(data, &fixture); err != nil {
		t.Fatalf("unmarshal golden fixture: %v", err)
	}
	if len(fixture.ChunkingCases) == 0 || len(fixture.TokenizationCases) == 0 {
		t.Fatalf("expected non-empty golden fixture cases")
	}

	for _, tc := range fixture.TokenizationCases {
		t.Run("tok/"+tc.ID, func(t *testing.T) {
			if got := store.TokenizeForMemoryFTS(tc.Input); got != tc.Expected {
				t.Fatalf("TokenizeForMemoryFTS(%q)\n got: %q\nwant: %q", tc.Input, got, tc.Expected)
			}
		})
	}

	for _, cc := range fixture.ChunkingCases {
		t.Run("chunk/"+cc.ID, func(t *testing.T) {
			_, fmLines := SplitFrontmatterLines(cc.RawMarkdown)
			if fmLines != cc.ExpectedFrontmatterLines {
				t.Fatalf("fmLines = %d, want %d", fmLines, cc.ExpectedFrontmatterLines)
			}
			got := ChunkMarkdownNote(cc.Path, cc.RawMarkdown, cc.FrontmatterOffset)
			if len(got) != len(cc.ExpectedChunks) {
				t.Fatalf("chunk count = %d, want %d\ngot: %+v", len(got), len(cc.ExpectedChunks), got)
			}
			for i, want := range cc.ExpectedChunks {
				g := got[i]
				if g.ChunkID != want.ChunkID || g.Ordinal != want.Ordinal || g.HeadingPath != want.HeadingPath ||
					g.StartLine != want.StartLine || g.EndLine != want.EndLine || g.CharCount != want.CharCount || g.Content != want.Content {
					t.Fatalf("chunk[%d] mismatch:\n got: %+v\nwant: %+v", i, g, want)
				}
			}
		})
	}
}

func TestSAG2MultiHopEval(t *testing.T) {
	fixturePath := filepath.Join("..", "..", "..", "..", "scripts", "fixtures", "memory-sag2-vectors.json")
	data, err := os.ReadFile(fixturePath)
	if err != nil {
		t.Fatalf("read golden fixture %s: %v", fixturePath, err)
	}
	var fixture struct {
		MultiHopEval struct {
			CorpusStats struct {
				NoteCount   int `json:"note_count"`
				ChunkCountN int `json:"chunk_count_n"`
			} `json:"corpus_stats"`
			Notes []struct {
				Path        string   `json:"path"`
				Title       string   `json:"title"`
				Tags        []string `json:"tags"`
				Aliases     []string `json:"aliases"`
				RawMarkdown string   `json:"raw_markdown"`
			} `json:"notes"`
			Queries []struct {
				ID                string   `json:"id"`
				Query             string   `json:"query"`
				Hops              int      `json:"hops"`
				BridgeType        string   `json:"bridge_type"`
				BridgeTerms       []string `json:"bridge_terms"`
				ExpectedPaths     []string `json:"expected_paths"`
				RequiredHop2Paths []string `json:"required_hop2_paths"`
			} `json:"queries"`
		} `json:"multihop_eval"`
	}
	if err := json.Unmarshal(data, &fixture); err != nil {
		t.Fatalf("unmarshal multihop_eval: %v", err)
	}

	vault := t.TempDir()
	for _, n := range fixture.MultiHopEval.Notes {
		writeFile(t, vault, n.Path, n.RawMarkdown)
	}

	ms, err := OpenStore(filepath.Join(t.TempDir(), "multihop.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()

	res, err := ms.ReindexVault(vault, true)
	if err != nil {
		t.Fatalf("ReindexVault: %v", err)
	}
	if res.Total != fixture.MultiHopEval.CorpusStats.NoteCount {
		t.Fatalf("note count = %d, want %d", res.Total, fixture.MultiHopEval.CorpusStats.NoteCount)
	}
	var chunkCount int
	if err := ms.db.QueryRow(`SELECT COUNT(*) FROM note_chunks;`).Scan(&chunkCount); err != nil {
		t.Fatalf("count note_chunks: %v", err)
	}
	if chunkCount != fixture.MultiHopEval.CorpusStats.ChunkCountN {
		t.Fatalf("chunk count N = %d, want %d", chunkCount, fixture.MultiHopEval.CorpusStats.ChunkCountN)
	}

	expectedHits := 0
	expectedTotal := 0
	for _, q := range fixture.MultiHopEval.Queries {
		t.Run(q.ID, func(t *testing.T) {
			mode := "notes"
			if q.Hops >= 2 {
				mode = "passage" // verify singular alias normalizes to "passages"
			}
			sr := ms.SearchNotes(SearchFilter{
				Query: q.Query,
				Hops:  q.Hops,
				Mode:  mode,
				Limit: 10,
			})
			wantMode := "notes"
			if q.Hops >= 2 {
				wantMode = "passages"
				if len(sr.Passages) == 0 {
					t.Fatalf("expected non-empty passages for mode=passages, got %+v", sr)
				}
			}
			if sr.Mode != wantMode {
				t.Fatalf("mode = %q, want %q", sr.Mode, wantMode)
			}
			if sr.Hops != q.Hops {
				t.Fatalf("hops = %d, want %d", sr.Hops, q.Hops)
			}

			gotByPath := map[string]NoteRecord{}
			for _, it := range sr.Items {
				gotByPath[it.Path] = it
			}
			for _, exp := range q.ExpectedPaths {
				expectedTotal++
				if _, ok := gotByPath[exp]; ok {
					expectedHits++
				} else {
					t.Errorf("missing expected path %q for query %q (got items: %v, activated: %v)", exp, q.Query, keysOfNotes(sr.Items), sr.ActivatedTerms)
				}
			}
			for _, req := range q.RequiredHop2Paths {
				it, ok := gotByPath[req]
				if !ok {
					t.Fatalf("missing required hop2 path %q (activated=%v)", req, sr.ActivatedTerms)
				}
				foundHop2 := false
				viaUnion := map[string]bool{}
				for _, mc := range it.MatchedChunks {
					if mc.Hop == 2 && len(mc.ViaTerms) > 0 {
						foundHop2 = true
						for _, vt := range mc.ViaTerms {
							viaUnion[vt] = true
						}
					}
				}
				if !foundHop2 {
					t.Errorf("expected hop=2 matched chunk with via_terms for %q, got %+v", req, it.MatchedChunks)
					continue
				}
				for _, bt := range q.BridgeTerms {
					if !viaUnion[bt] {
						t.Errorf("expected bridge term %q in note via_terms union %v for %q (chunks=%+v)", bt, viaUnion, req, it.MatchedChunks)
					}
				}
			}
			if q.ID == "explicit_wikilink_bridge" {
				for _, tTerm := range sr.ActivatedTerms {
					if tTerm == "所有" {
						t.Errorf("expected Chinese stopword '所有' filtered from activated_terms, got %v", sr.ActivatedTerms)
					}
				}
			}
			// Verify no duplicate chunk_ids in passages or per-note matched_chunks.
			seenPassages := map[string]bool{}
			for _, p := range sr.Passages {
				if seenPassages[p.ChunkID] {
					t.Errorf("duplicate chunk_id %q in passages", p.ChunkID)
				}
				seenPassages[p.ChunkID] = true
			}
			for _, it := range sr.Items {
				seenMC := map[string]bool{}
				for _, mc := range it.MatchedChunks {
					if seenMC[mc.ChunkID] {
						t.Errorf("duplicate chunk_id %q in matched_chunks for %s", mc.ChunkID, it.Path)
					}
					seenMC[mc.ChunkID] = true
				}
			}
			if q.Hops == 1 {
				for _, it := range sr.Items {
					for _, mc := range it.MatchedChunks {
						if mc.Hop != 1 || len(mc.ViaTerms) > 0 {
							t.Errorf("single-hop query returned unexpected hop=%d via=%v", mc.Hop, mc.ViaTerms)
						}
					}
				}
			}
		})
	}
	recall := float64(expectedHits) / float64(expectedTotal)
	t.Logf("multihop_eval Recall@10 = %.2f%% (%d/%d)", recall*100, expectedHits, expectedTotal)
	if recall < 0.80 {
		t.Fatalf("Recall@10 %.2f%% < 80%%", recall*100)
	}
}

func keysOfNotes(items []NoteRecord) []string {
	out := make([]string, 0, len(items))
	for _, it := range items {
		out = append(out, it.Path)
	}
	return out
}

func TestSAG2Performance500Notes(t *testing.T) {
	vault := t.TempDir()
	for i := 0; i < 500; i++ {
		bridge := fmt.Sprintf("bridgeentity%03d", i%50)
		content := fmt.Sprintf(
			"---\ntype: concept\ntags: [bench, group%d]\naliases: [perf_%d]\n---\n\n# Note %d %s\n\n## Overview\n\n这是一个用于性能基准测试的笔记，包含代码标识符 AIMemoryVaultEngine_%d 和关联实体 %s。\n\n## Details\n\n更多实现细节与 [[10-Wiki/note_%03d]] 关联引用，确保 SQLite FTS5 查询与双跳扩展延迟低。\n",
			i%10, i, i, bridge, i, bridge, (i+1)%500,
		)
		writeFile(t, vault, fmt.Sprintf("10-Wiki/note_%03d.md", i), content)
	}

	ms, err := OpenStore(filepath.Join(t.TempDir(), "bench500.sqlite"))
	if err != nil {
		t.Fatalf("OpenStore: %v", err)
	}
	defer ms.Close()

	startReindex := time.Now()
	res, err := ms.ReindexVault(vault, true)
	reindexDur := time.Since(startReindex)
	if err != nil || res.Total != 500 {
		t.Fatalf("ReindexVault 500 failed: res=%+v err=%v", res, err)
	}

	// Warm up one query then measure average of 10 runs for stability.
	_ = ms.SearchNotes(SearchFilter{Query: "性能基准 bridgeentity001", Hops: 1, Limit: 20})
	start1 := time.Now()
	for i := 0; i < 10; i++ {
		sr := ms.SearchNotes(SearchFilter{Query: fmt.Sprintf("性能基准 bridgeentity%03d", i%10), Hops: 1, Limit: 20})
		if sr.TotalMatched == 0 {
			t.Fatalf("expected 1-hop hits on iteration %d", i)
		}
	}
	hop1Avg := time.Since(start1) / 10

	start2 := time.Now()
	for i := 0; i < 10; i++ {
		sr := ms.SearchNotes(SearchFilter{Query: fmt.Sprintf("性能基准 bridgeentity%03d", i%10), Hops: 2, Mode: "hybrid", Limit: 20})
		if sr.TotalMatched == 0 || sr.Hops != 2 {
			t.Fatalf("expected 2-hop hits on iteration %d", i)
		}
	}
	hop2Avg := time.Since(start2) / 10

	t.Logf("500-note benchmark: reindex=%v, 1-hop avg=%v, 2-hop avg=%v", reindexDur, hop1Avg, hop2Avg)
	if hop1Avg >= 10*time.Millisecond {
		t.Errorf("1-hop avg %v exceeded 10ms target", hop1Avg)
	}
	if hop2Avg >= 35*time.Millisecond {
		t.Errorf("2-hop avg %v exceeded 35ms target", hop2Avg)
	}
	if reindexDur >= 300*time.Millisecond {
		t.Logf("NOTE: pure-Go modernc.org/sqlite 500-note reindex took %v (target <300ms)", reindexDur)
	}
}
