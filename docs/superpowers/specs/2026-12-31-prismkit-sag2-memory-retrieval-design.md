# PrismKit AI Memory SAG2 Retrieval — Cross-Language Frozen Design Spec

**Date:** 2026-12-31  
**Status:** Frozen (Cross-Language Contract: Go `prism-node` & macOS Swift `PrismKit`)  
**Schema Version:** `index_schema_version = "2"` (`memory.sqlite`)  
**Golden Test Vectors:** [`scripts/fixtures/memory-sag2-vectors.json`](../../../scripts/fixtures/memory-sag2-vectors.json)

---

## 1. Goals & Scope

Upgrade PrismKit's local AI Memory & LLM Wiki retrieval index (`memory.sqlite`) across both **Go (`clients/prism-node/internal/memory`)** and **macOS Swift (`Sources/PrismKit/AIMemory`)** so both runtimes share identical, deterministic behavior across three phases:

1. **Phase 1 — Structured Chunking, Code Subword Tokenization & Schema v2**
   - Deterministic heading-aware Markdown chunking with exact 1-based original file line numbers (`L<start>-L<end>`).
   - Code-identifier subword splitting layered on top of existing CJK overlapping bigrams (`TokenizeForMemoryFTS`).
   - Column-weighted SQLite FTS5 BM25 ranking over `note_chunks_fts` with automatic single-transaction Schema v2 migration.
2. **Phase 2 — Dual-Track Two-Hop Retrieval & API/CLI Contract**
   - Hop 1 BM25 anchor selection + Track A (`note_links` bidirectional 1-degree wikilinks) + Track B (`note_chunks_vocab` IDF-filtered implicit entity bridging) + score fusion.
   - Backward-compatible JSON fields (`matched_chunks`, `hops`, `mode`, `activated_terms`, `passages`) and HTTP/CLI flags.
3. **Phase 3 — Optional External Reranker**
   - Configurable post-retrieval reranking (`off` | `rerank_api` | `openai_decision`) with strict timeout bounding and silent fallback to Phase 2 scores.

Existing `TokenizeForFTS` / `tokenizeForFTS` (used by AI Sessions Hub and legacy `notes_fts`) **MUST remain unchanged**.

---

## 2. SQLite Schema v2 (`memory.sqlite`)

### 2.1 Preserved Tables
Keep all existing tables and indexes intact for backward compatibility:
- `memory_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)`
- `notes(...)`
- `notes_fts` (retained if existing tests or legacy queries reference it)
- `note_links(source_path, raw_target, resolved_path, exists_flag, alias)`
- `inbox_items(...)`
- `distilled_sessions(...)`

### 2.2 New Schema v2 Objects

```sql
CREATE TABLE IF NOT EXISTS note_chunks (
    chunk_id     TEXT PRIMARY KEY,          -- "<path>#<ordinal>"
    path         TEXT NOT NULL,
    ordinal      INTEGER NOT NULL,          -- 0-based sequential index per note
    heading_path TEXT NOT NULL DEFAULT '',  -- H1..H4 stack joined by " > "
    start_line   INTEGER NOT NULL,          -- 1-based original file line number
    end_line     INTEGER NOT NULL,          -- 1-based original file line number
    char_count   INTEGER NOT NULL,          -- Unicode scalars / runes count of content
    content      TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_note_chunks_path
    ON note_chunks(path, ordinal);

CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_fts USING fts5(
    chunk_id     UNINDEXED,
    path         UNINDEXED,
    title,
    heading_path,
    meta_tokens,
    body,
    tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS note_chunks_vocab
    USING fts5vocab(note_chunks_fts, row);
```

Column mapping for `note_chunks_fts`:
| Column Index | Name | Indexed? | BM25 Weight | Source |
| --- | --- | --- | --- | --- |
| 0 | `chunk_id` | `UNINDEXED` | `0.0` | `"<path>#<ordinal>"` |
| 1 | `path` | `UNINDEXED` | `0.0` | Vault-relative path |
| 2 | `title` | Yes | `10.0` | `TokenizeForMemoryFTS(note.title)` |
| 3 | `heading_path` | Yes | `6.0` | `TokenizeForMemoryFTS(chunk.heading_path)` |
| 4 | `meta_tokens` | Yes | `4.0` | `TokenizeForMemoryFTS(join(aliases + tags, " "))` |
| 5 | `body` | Yes | `1.0` | `TokenizeForMemoryFTS(chunk.content)` |

### 2.3 BM25 Weighting Rule (Critical)

SQLite FTS5 `bm25()` requires **one weight argument per declared column**, including `UNINDEXED` columns:

```sql
bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0)
```

- Order ascending in SQL (`ORDER BY bm25(...) ASC`) because FTS5 returns more negative values for better matches.
- Expose positive relevance score as:
  ```text
  lexicalScore = -bm25Val
  ```
- During `reindex`, updates and deletions of a note MUST atomically remove stale rows from both `note_chunks` and `note_chunks_fts` before inserting new chunks.

### 2.4 Automatic Schema Migration

- Track index version in `memory_meta` under key `index_schema_version` with target value `"2"`.
- On store initialization (or prior to search), if `index_schema_version != "2"` and `notes` is non-empty:
  - Run a **single transaction** that clears `note_chunks` and `note_chunks_fts`, rebuilds chunks for every row in `notes`, indexes all columns with `TokenizeForMemoryFTS`, and upserts `memory_meta('index_schema_version', '2')`.
  - When rebuilding from `notes.body` (frontmatter already stripped), compute:
    ```text
    frontmatterOffset = max(0, notes.line_count - exactLineCount(notes.body))
    ```
- If `index_schema_version != "2"` and `notes` is empty, simply set `index_schema_version = "2"`.

---

## 3. Deterministic Markdown Chunking

Functions:
- Go: `ChunkMarkdownNote(relPath, rawOrBody string, frontmatterOffset int) []NoteChunk`
- Swift: `AIMemoryChunker.chunkMarkdownNote(relPath:rawOrBody:frontmatterOffset:) -> [AIMemoryNoteChunk]`

### 3.1 Constants
- `maxChars = 1000` (Unicode scalars / runes)
- `overlapLineMax = 800` (Unicode scalars / runes)

### 3.2 Normalization & Frontmatter Offset
1. Convert all `\r\n` and `\r` to `\n`.
2. Split into lines matching `ExactLineCount` semantics: drop **one** trailing empty element caused by a final `\n`.
3. Determine `fmLines`:
   - If `frontmatterOffset >= 0`, use it directly (`bodyLines = allLines`).
   - If `frontmatterOffset < 0` (full raw Markdown), check whether `len(allLines) >= 2 && trimSpace(allLines[0]) == "---"` and there exists a subsequent line `i >= 1` with `trimSpace(allLines[i]) == "---"`.
     - If found: `fmLines = i + 1`, `bodyLines = allLines[i+1:]`.
     - Otherwise: `fmLines = 0`, `bodyLines = allLines`.
4. Line number mapping: body line at 0-based index `idx` corresponds to original file 1-based line number:
   ```text
   origLineNo = fmLines + idx + 1
   ```

### 3.3 Empty Body Placeholder
If `bodyLines` is empty or contains only whitespace-only lines, emit exactly one placeholder chunk:
```json
{
  "chunk_id": "<path>#0",
  "ordinal": 0,
  "heading_path": "",
  "start_line": "max(1, totalLines)",
  "end_line": "max(1, totalLines)",
  "char_count": 0,
  "content": ""
}
```
where `totalLines` is `len(allLines)` when `frontmatterOffset < 0`, or `fmLines + len(allLines)` when `frontmatterOffset >= 0`.

### 3.4 Fenced Code Block Protection
Maintain `inFence`, `fenceChar` (`` ` `` or `~`), and `fenceLen` (`>= 3`):
- On each line, inspect `trimmed = trimSpace(line)`.
- When `!inFence`: if `trimmed` starts with 3 or more consecutive `` ` `` or `~`, enter fence state recording `fenceChar` and `fenceLen`.
- When `inFence`: if `trimmed` starts with at least `fenceLen` consecutive `fenceChar` followed only by whitespace, close fence state.
- Lines inside a fenced code block (including `# comment` lines) **MUST NEVER** be parsed as ATX headings.

### 3.5 ATX Headings, Stack & Empty Parent Skipping
Only when `!inFence`, match `^(#{1,4})\s+(.+)$`:
- `level` is the count of leading `#` (`1..4`).
- `title` = trim whitespace, strip optional trailing closing hashes matching `\s+#+$`, trim whitespace again.
- Maintain a 4-slot heading stack `stack[0..3]` (H1..H4):
  - Set `stack[level - 1] = title`
  - Clear `stack[level..3] = ""`
  - `heading_path` = non-empty entries of `stack` joined by `" > "`.
- Every heading line starts a new Section containing that heading line and all following lines until the next ATX heading (or EOF). Lines before the first heading form a preamble Section with `heading_path = ""`.
- **Empty parent heading rule:** For a Section, trim leading and trailing blank lines (`trimSpace(line) == ""`).
  - If no non-blank lines remain, skip the Section.
  - If the Section was started by a heading, has **only 1 non-blank line** (the heading line itself), AND is immediately followed by another heading Section with `next.level > current.level`, **do not emit a standalone chunk** for it.
  - Otherwise, emit chunk(s) for the Section.

### 3.6 Character Counting & Oversized Section Splitting
- `char_count` MUST count **Unicode scalars / runes** (`len([]rune(s))` in Go, `s.unicodeScalars.count` in Swift, `len(s)` in Python 3) — **not** UTF-8 bytes or UTF-16 code units.
- For each emitted Section (with leading/trailing blank lines trimmed):
  - `content = join(lines, "\n")`
  - `start_line` = `origLineNo` of the first non-blank line
  - `end_line` = `origLineNo` of the last non-blank line
  - If `char_count(content) <= 1000`, emit as one chunk.
- If `char_count(content) > 1000`:
  1. Partition the Section into atomic blocks:
     - Outside a fence: each single line is one block.
     - Inside a fence: opening fence through closing fence (inclusive, or EOF if unclosed) is one atomic block — **unless** that single fenced block itself exceeds `1000` scalars, in which case expand it into individual line blocks.
  2. Greedily pack blocks into the current sub-chunk while keeping `char_count <= 1000` (counting `"\n"` separators between lines). If a single atomic line alone exceeds `1000` scalars, emit it alone without splitting mid-line.
  3. Trim leading/trailing blank lines of each sub-chunk to compute exact `start_line`, `end_line`, `char_count`, and `content`.
  4. **Overlap rule:** Before packing the next sub-chunk, take the previous sub-chunk's last non-blank natural line (`lastLine`). If `char_count(lastLine) < 800` AND `char_count(lastLine) + 1 + char_count(nextBlock) <= 1000`, prepend `lastLine` to the next sub-chunk. (Lines `>= 800` scalars never overlap to prevent infinite loops; skipping overlap when `lastLine + nextBlock > 1000` guarantees forward progress and strict `<= 1000` adherence.)
- Assign `ordinal = 0, 1, 2, ...` across all emitted chunks in document order and `chunk_id = "<path>#<ordinal>"`.

---

## 4. Code Subword + CJK Bigram Tokenization

Functions:
- Go: `store.TokenizeForMemoryFTS(text string) string` (keep `store.TokenizeForFTS` unchanged)
- Swift: `AISessionStore.tokenizeForMemoryFTS(_ text: String) -> String` (keep `AISessionStore.tokenizeForFTS` unchanged)

### 4.1 Tokenization Algorithm
1. Scan characters left to right, classifying into three buckets:
   - **CJK rune:** `0x4E00..0x9FFF`, `0x3400..0x4DBF`, `0x3040..0x309F`, `0x30A0..0x30FF`, `0xAC00..0xD7AF`.
   - **Identifier character:** `isLetter(r) || isDigit(r) || r == '_'` (non-CJK).
   - **Separator:** everything else (including `-`, `/`, `.`, `#`, `=`, whitespace, punctuation).
2. **CJK run flush:** same as `TokenizeForFTS` — length 1 emits the single character; length `>= 2` emits overlapping bigrams (`run[i..i+2]`).
3. **Identifier run flush (`w`):**
   - First emit `w` preserving original text.
   - Split `w` on `_`, then split each non-empty segment at ASCII CamelCase boundaries before index `i > 0`:
     - `isASCIILower(seg[i-1]) && isASCIIUpper(seg[i])` (`aB`)
     - `isASCIIUpper(seg[i-1]) && isASCIIUpper(seg[i]) && i+1 < len(seg) && isASCIILower(seg[i+1])` (`ABc`)
   - Lowercase each subtoken. Keep it only if:
     - `len(sub) >= 2` OR `sub` contains at least one ASCII digit (`0..9`), AND
     - `sub` has not been seen yet in the per-word dedup set initialized with `{lowercase(w)}`.
   - Append kept subtokens after `w` in discovery order.
4. Join all emitted tokens with a single ASCII space `" "`.

### 4.2 Reference Examples
| Input | Output |
| --- | --- |
| `AIMemoryVaultEngine` | `AIMemoryVaultEngine ai memory vault engine` |
| `shunsync_v2_key` | `shunsync_v2_key shunsync v2 key` |
| `HTMLParser` | `HTMLParser html parser` |
| `prism-memory` | `prism memory` |
| `零证书E2EE协议` | `零证 证书 E2EE 协议` |
| `龙` | `龙` |
| `双跳检索策略` | `双跳 跳检 检索 索策 策略` |
| `getXValue_a_v2` | `getXValue_a_v2 get value v2` |
| `sqlite` | `sqlite` |

> **Important SQLite `unicode61` Note:** Because SQLite FTS5's default `unicode61` tokenizer treats `_` as a separator (not a `tokenchar`), `note_chunks_vocab` stores individual alphanumeric tokens such as `x25519`, `modernc`, `m4pro`, `shunsync`, `v2`, `key` — **not** underscored compounds like `fragkey_x25519`. Track B candidate extraction (Section 5.3) must split candidates on non-alphanumeric characters (matching `unicode61`) before querying `note_chunks_vocab`.

---

## 5. Phase 2: Dual-Track Two-Hop Retrieval & Contracts

### 5.1 JSON Schemas

#### `MatchedChunk`
```json
{
  "chunk_id": "10-Wiki/lan-pairing-e2ee.md#0",
  "path": "10-Wiki/lan-pairing-e2ee.md",
  "heading_path": "局域网扫码互传 > 二维码密钥交换",
  "start_line": 9,
  "end_line": 12,
  "snippet": "手机端扫描二维码后直接解析 URL Fragment 中的密钥参数...",
  "score": 1.0,
  "hop": 1,
  "via_terms": ["x25519"]
}
```
- `via_terms`: `omitempty` (omitted for Hop 1 chunks).
- `hop`: `1` (direct FTS match) or `2` (expanded via Track A or Track B).

#### `NoteRecord` Additions
- New optional field: `matched_chunks: []MatchedChunk` (`json:"matched_chunks,omitempty"`, up to top 3 chunks per note).
- `snippet` prefix derived from the note's highest-scoring matched chunk:
  - When `heading_path` is non-empty:
    `[<heading_path> · L<start_line>-L<end_line>] <excerpt>`
  - When `heading_path` is empty:
    `[L<start_line>-L<end_line>] <excerpt>`
- All existing `NoteRecord` fields remain unchanged.

#### `SearchResponse` Additions
```json
{
  "ok": true,
  "query": "PIN 根证书",
  "total_matched": 2,
  "hops": 2,
  "mode": "hybrid",
  "activated_terms": ["fragment", "url", "x25519"],
  "items": [],
  "passages": []
}
```
- `hops`: effective hop count executed (`1` or `2`).
- `mode`: retrieval mode string (`"notes"` | `"passages"` | `"hybrid"` — default `"notes"` or `"hybrid"` per caller).
- `activated_terms`: `omitempty` — Track B vocab terms actually activated in Hop 2.
- `passages`: `omitempty` — flat chunk-level ranked list when requested (`--passages` or `mode=passages`/`hybrid`).

### 5.2 Single-Hop (`hops == 1`)
1. Query `note_chunks_fts` using `bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0)` ordered `ASC`, computing `lexicalScore = -bm25Val`.
2. Preserve single-char CJK `LIKE` fallback and all existing structured filters (`layer`, `type`, `tag`, `reviewed`, `smart`).
3. Aggregate by note `path`, populate `matched_chunks` (top 3 chunks), and format `snippet` with the chunk location prefix.

### 5.3 Dual-Track Two-Hop (`hops >= 2`)
1. **Hop 1 Candidates:** Fetch top `40` chunks from `note_chunks_fts` by BM25.
2. **Anchor Scoring & Selection:**
   - Normalize Hop 1 chunk scores against `maxScore = max(hop1.lexicalScore)`:
     ```text
     normScore = lexicalScore / maxScore
     ```
   - Add `+0.25` heading bonus if any lowercased query term appears in `lower(chunk.heading_path)`.
   - Sort descending and select **Top `6` Anchors**.
   - Record all Hop 1 visited note paths (and chunk IDs).
3. **Track A — Explicit Wikilink Graph Expansion:**
   - For each Anchor's `path`, query `note_links` for 1-degree **bidirectional** neighbors (`source_path = anchor.path` with non-null `resolved_path`, AND `resolved_path = anchor.path`).
   - Exclude already-visited notes; tag discovered neighbors with `via_terms = ["[[wikilink]]"]`.
4. **Track B — Implicit Vocab IDF Bridge Expansion:**
   - Extract lowercase candidate tokens (matching `unicode61` alphanumeric units, `len >= 2`) from each Anchor's hit sentence (or full chunk content when no single sentence isolates the match).
   - Count `anchorHitCount` (number of anchors containing the candidate term).
   - Query `note_chunks_vocab` (`SELECT doc FROM note_chunks_vocab WHERE term = ?`) with total chunk count `N = COUNT(*) FROM note_chunks`.
   - Filter terms strictly to:
     ```text
     doc >= 2  AND  doc <= max(3, int(0.20 * N))
     ```
   - Score each surviving term by:
     ```text
     termScore = anchorHitCount * ln((N - doc + 0.5) / (doc + 0.5) + 1)
     ```
   - Take the **Top `8`** activated terms (descending `termScore`, tie-break lexicographically ascending for determinism).
   - Execute an FTS5 `OR` query across those activated terms (excluding already-visited chunks/notes as configured), fetching **Top `30`** Hop 2 chunks.
5. **Hop 2 Score Fusion:**
   - Normalize Hop 2 lexical scores against the max Hop 2 score (`hop2NormScore`).
   - Track `bestParentAnchorScore` (highest normalized Anchor score that triggered the edge/term) and `via_terms` (deduplicated bridge tokens or `"[[wikilink]]"`).
   - Compute fused score:
     ```text
     hop2Score = 0.70 * hop2NormScore
               + 0.25 * bestParentAnchorScore
               + 0.05 * min(3, len(via_terms))
     ```
6. Merge Hop 1 and Hop 2 results honoring structured filters and `limit`; mark each `MatchedChunk.hop` (`1` or `2`).

### 5.4 HTTP Gateway & CLI Flags

#### `GET /v1/memory/search`
Existing params: `q`, `layer`, `type`, `tag`, `reviewed`, `smart`, `limit`.  
New query params:
- `hops` (optional integer, default from `config.default_search_hops`, `1` or `2`)
- `mode` (optional string: `notes` | `passages` | `hybrid`)
- `rerank` (optional boolean: `true`/`1` or `false`/`0`; triggers Phase 3 when provider configured)

#### `prism-memory search`
Existing flags: `--layer`, `--type`, `--tag`, `--reviewed`, `--limit`, `--json`.  
New flags:
- `--hops <N>` (integer, `1` or `2`)
- `--multi-hop` (shorthand for `--hops 2`)
- `--mode <notes|passages|hybrid>`
- `--passages` (include/print top `passages` chunk matches)
- `--rerank` (request Phase 3 reranking when enabled)

---

## 6. Phase 3: Optional Reranker Configuration

New `MemoryConfig` fields (Go `config.MemoryConfig` / Swift `AIMemoryConfig`):

| JSON Key | Type | Default | Constraints / Notes |
| --- | --- | --- | --- |
| `default_search_hops` | `int` | `1` | Clamped to `1` or `2` |
| `rerank_provider` | `string` | `"off"` | One of `"off"`, `"rerank_api"`, `"openai_decision"` |
| `rerank_endpoint` | `string` | `""` | HTTP(S) endpoint URL |
| `rerank_model` | `string` | `""` | Model identifier sent in provider payload |
| `rerank_api_key` | `string` | `""` | **Env precedence:** `PRISM_MEMORY_RERANK_API_KEY` overrides config value |
| `rerank_timeout_ms` | `int` | `1500` | Clamped to `(0, 5000]`; default `1500`, hard cap `5000` |

**Failure & Degradation Contract:**
- If `rerank_provider == "off"`, endpoint is empty, API key is absent (when required), HTTP returns non-2xx, JSON parsing fails, or the request exceeds `rerank_timeout_ms`, the search handler **MUST silently degrade** to Phase 2 ranking and return HTTP `200` with valid results.
- Never log or expose `rerank_api_key` or `PRISM_MEMORY_RERANK_API_KEY` in API responses, CLI output, or error messages.

---

## 7. Golden Test Vectors & Verification Matrix

[`scripts/fixtures/memory-sag2-vectors.json`](../../../scripts/fixtures/memory-sag2-vectors.json) is the single source of truth shared by Go and Swift unit tests:

1. **`chunking_cases`** (5 cases, every `start_line`, `end_line`, `char_count`, and `content` slice mathematically verified against normalized raw lines):
   - `frontmatter_fence_empty_parent`: 6-line YAML frontmatter, fenced Python block containing `# python comment`, skipped empty parent H1 heading, H2 (`L10-L18`, 191 scalars) and H3 (`L20-L22`, 81 scalars).
   - `long_section_overlap_split`: single section > 1000 Unicode scalars split into `#0` (`L1-L5`, 898 scalars) and `#1` (`L5-L7`, 665 scalars) with exact 1-line overlap at `L5`.
   - `empty_body_placeholder`: 4-line frontmatter + whitespace body -> `#0`, `""`, `L6-L6`, 0 scalars.
   - `crlf_and_tilde_fence`: CRLF endings normalized to LF, trailing `###` stripped, `~~~` fence protects `# not a heading` (`L4-L10`, 93 scalars).
   - `zero_byte_empty_file`: empty string -> `#0`, `""`, `L1-L1`, 0 scalars.
2. **`tokenization_cases`** (10 cases):
   - Covers `AIMemoryVaultEngine`, `shunsync_v2_key`, `HTMLParser`, `prism-memory`, `零证书E2EE协议`, single-char CJK `龙`, multi-char CJK `双跳检索策略`, single-letter fragment drop `getXValue_a_v2`, lowercase dedup `sqlite`, and empty string.
3. **`multihop_eval`** (6 simulated Vault notes, real SQLite FTS5 + `fts5vocab` verification):
   - Corpus stats: `N = 18` chunks, `hop2_df_min = 2`, `hop2_df_max = max(3, int(0.20 * 18)) = 3`.
   - Verified bridge term DF distribution (all strictly in `[2, 3]`):
     - `x25519` (from `#k=` x25519): `doc = 2`, `cnt = 2`, `idf = 2.028148`
     - `modernc` (from `modernc.org/sqlite`): `doc = 2`, `cnt = 2`, `idf = 2.028148`
     - `m4pro` (from `mbp-m4pro`): `doc = 2`, `cnt = 2`, `idf = 2.028148`
   - 5 evaluation queries:
     - 3 implicit Track B vocab-bridge queries (`PIN 根证书` -> `shunsync-protocol-notes.md` via `x25519`; `WAL busy_timeout` -> `cross-platform-ci-build.md` via `modernc`; `ComfyUI 模板` -> `mac-workstation-profile.md` via `m4pro`).
     - 1 explicit Track A wikilink-bridge query (`HMAC 密文` -> `mac-workstation-profile.md` via `[[mac-workstation-profile]]`).
     - 1 single-hop direct hit query (`shunsync_v2_key` -> `shunsync-protocol-notes.md`, `hops = 1`, no Hop 2 expansion).

Validation command:
```bash
python3 -m json.tool scripts/fixtures/memory-sag2-vectors.json > /dev/null
```
