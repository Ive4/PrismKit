# PrismKit AI Sessions Hub — Architecture & Protocol Spec

**Date:** 2026-12-28  
**Protocol:** `PrismSessionSync v1`  
**Scope:** Local multi-tool AI coding session indexing, cross-device E2E-authenticated sync over Tailscale/LAN, loopback HTTP gateway (`127.0.0.1:11436`), and 3-layer progressive disclosure CLI/Skill (`prism-sessions` / `ai-session-digest`).

---

## 1. Overview & Goals

Modern AI coding workflows scatter conversation history across many local tools (Antigravity, Claude Code, Codex, T3 Code, Alma/Herdr, Gemini CLI, OpenCode, Cursor, Windsurf, Pi, Amp, Hermes, Aider) and multiple machines (macOS/Windows/Linux).

PrismKit AI Sessions Hub provides:
- **Zero-mutation local ingestion:** Strictly read-only incremental scanning (including `SQLITE_OPEN_READONLY` with immutable URI / temp-copy fallback for live databases).
- **Privacy-first sanitization:** Collapses huge tool outputs, `<SYSTEM_MESSAGE>` blocks, and Base64 blobs, and redacts API keys/tokens before indexing or sending over the network.
- **Orchestrator deduplication:** Merges wrapper transcripts (`t3code`, `alma`) with underlying runner transcripts (`codex`, `claude`) on the same node without losing richer turns or touched files.
- **Full-text search (EN + CJK):** SQLite WAL + FTS5 (`unicode61`) paired with CJK bigram tokenization so both Chinese and English queries hit reliably.
- **3-layer progressive disclosure:** `digest` (L1 summary) → `outline` (L2 per-turn preview) → `excerpt` / `handoff` (L3 exact turn slice or continuation brief).
- **Decentralized peer sync (`PrismSessionSync v1`):** Ed25519 identity + 6-digit pairing ticket + signed HTTP requests with timestamp & nonce replay defense, designed for direct Tailscale or LAN connections.

---

## 2. Canonical Data Model

### 2.1 Tool Identifiers (`tool`, lowercase)
Default enabled (13): `antigravity`, `claude`, `codex`, `t3code`, `alma`, `gemini`, `opencode`, `cursor`, `windsurf`, `pi`, `amp`, `hermes`, `aider`.  
Optional user-defined: `custom`.

### 2.2 `CanonicalTurn` (snake_case JSON)
```json
{
  "turn_index": 1,
  "timestamp_ms": 1766900000000,
  "user_text": "...",
  "assistant_text": "...",
  "tool_summary": ["edit Sources/App.swift", "run swift test -> exit 0"]
}
```

### 2.3 `CanonicalSession` (snake_case JSON)
```json
{
  "global_id": "<node_id>:<tool>:<raw_session_id>",
  "raw_session_id": "...",
  "node_id": "...",
  "node_name": "mbp-m4pro",
  "platform": "macos",
  "tool": "codex",
  "via_orchestrator": "t3code",
  "project_path": "...",
  "project_name": "...",
  "git_branch": "...",
  "title": "...",
  "models": ["..."],
  "touched_files": ["..."],
  "started_at_ms": 1766900000000,
  "updated_at_ms": 1766900600000,
  "turn_count": 4,
  "turns": []
}
```

---

## 3. Tool Adapters & Incremental Ingestion

| Tool | Source Path | Format |
| --- | --- | --- |
| `antigravity` | `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` | JSONL |
| `claude` | `~/.claude/projects/**/*.jsonl` | JSONL |
| `codex` | `~/.codex/sessions/**/*.jsonl`, `~/.codex/archived_sessions/**/*.jsonl` | JSONL |
| `t3code` | `~/.t3/userdata/statev2.sqlite` (or `state.sqlite`) | SQLite RO + dynamic `sqlite_master` inspection |
| `alma` | `~/Library/Application Support/Alma`, `~/.alma`, `~/.herdr` | JSON / JSONL |
| `gemini` | `~/.gemini/tmp/*/chats/session-*.json` | JSON |
| `opencode` | `~/.local/share/opencode/storage/` | JSON |
| `cursor` / `windsurf` | `~/Library/Application Support/{Cursor,Windsurf}/User/{globalStorage,workspaceStorage/*}/state.vscdb` | SQLite RO (`ItemTable` / `cursorDiskKV`) |
| `pi` | `~/.pi/agent/sessions/**/*.jsonl` | JSONL |
| `amp` | `~/.local/share/amp/threads/**/*.json*` | JSON / JSONL |
| `hermes` | `~/.hermes/sessions/**/*` | JSON / JSONL |
| `aider` | `.aider.chat.history.md` / `.jsonl` in configured custom directories | Markdown / JSONL |
| `custom` | User-specified `AISessionCustomSource.directoryPath` | JSON / JSONL / MD |

Each file is tracked by `(path, mtime_ms, size_bytes)` in `scan_cursors` so unchanged files are skipped on refresh.

---

## 4. Orchestrator Deduplication

When `deduplicateOrchestrators` is enabled, sessions from `t3code` or `alma` are merged with underlying `codex` or `claude` sessions on the same `node_id` when either:
1. The orchestrator session explicitly references the child session ID (in `raw_session_id` / metadata / `global_id`), OR
2. Normalized `project_path` matches, first prompt hash matches, and `|started_at_ms_a - started_at_ms_b| <= 15_000`.

The merged session preserves the richer turn list and union of `touched_files` / `models`, prefers the non-empty orchestrator title, and records `via_orchestrator`.

---

## 5. `PrismSessionSync v1` Wire & Crypto Protocol

### 5.1 Identity & Fingerprint
- Ed25519 keypair (`CryptoKit.Curve25519.Signing`).
- Persisted with `0o600` permissions in `~/Library/Application Support/PrismKit/AISessions/`:
  - Master: `master_identity.json`
  - Worker: `worker_identity.json`, `pair_ticket.json`, `authorized_masters.json`
- Key fingerprint / Node ID:
  ```text
  id_or_fp = hexLower(SHA256(raw32ByteEd25519PublicKey)[0..<16])  // 32 lowercase hex chars
  ```

### 5.2 Pairing URI
```text
prism-node://pair?host=<host:port>&id=<node_id>&name=<percent_encoded_name>&os=<macos|windows|linux>&fp=<32hex_node_pub_fp>&code=<6digits>
```

### 5.3 Worker Endpoints (Default Port `37225`)
1. `GET /v1/health` (unauthenticated)  
   Returns `{ "ok": true, "proto": 1, "node_id", "node_name", "platform", "pub_key", "fp", "pairing_open" }`.
2. `POST /v1/pair/exchange`  
   Request: `{ "code", "master_id", "master_name", "master_pub_key", "timestamp_ms", "master_sig" }`  
   - `master_sig = Ed25519Sign(MasterPriv, UTF8("prism-pair:v1:\(node_id):\(code):\(timestamp_ms)"))`  
   - Worker verifies active 300s ticket (max 5 failed attempts invalidates), constant-time code compare, `|now_ms - timestamp_ms| <= 120_000`, and `master_sig`.  
   - Worker persists master to `authorized_masters.json` (`0600`) and deletes `pair_ticket.json`.  
   Response: `{ "ok": true, "node_id", "node_name", "platform", "node_pub_key", "fp", "node_sig" }`  
   - `node_sig = Ed25519Sign(NodePriv, UTF8("prism-paired:v1:\(master_id):\(code):\(timestamp_ms)"))`  
   - Master verifies expected `fp` (if supplied) and `node_sig`.
3. Signed Session Routes (`/v1/sessions/*`)  
   Headers:
   - `X-Prism-Master-ID`: master node ID
   - `X-Prism-Timestamp`: unix epoch ms (decimal)
   - `X-Prism-Nonce`: 32-char lowercase hex (16 random bytes)
   - `X-Prism-Signature`: base64 64-byte Ed25519 signature  
   Canonical signing input:
   ```text
   prism-auth:v1\n<METHOD_UPPER>\n<REQUEST_TARGET>\n<timestamp>\n<nonce>
   ```
   Worker checks authorized master, `|now_ms - timestamp| <= 60_000`, nonce unused in 120s cache, and signature validity.
4. `GET /v1/sessions/changes?since=<cursor_ms>&limit=<int>` → incremental `CanonicalSession` array with turns, `next_cursor_ms`, `has_more`.
5. `GET /v1/sessions/search?q=<str>&tool=<csv>&days=<int>&limit=<int>` → summary results (`turns: []`).
6. `GET /v1/sessions/detail?id=<global_id>` → full `CanonicalSession` including `turns`.

---

## 6. Storage (`hub.sqlite`) & CJK FTS5

Location: `~/Library/Application Support/PrismKit/AISessions/hub.sqlite` (WAL mode).
- `sessions`: canonical metadata + JSON arrays (`models_json`, `touched_files_json`).
- `session_turns`: `(global_id, turn_index)` PK, sanitized user/assistant text & tool summary JSON.
- `sessions_fts`: `fts5(global_id UNINDEXED, title, project_name, content, tokenize='unicode61')`.  
  CJK runs are expanded into overlapping bigrams at index and query time so Chinese substring queries match deterministically without external tokenizer dependencies.
- `scan_cursors`: incremental local file tracking.
- `node_cursors`: remote worker sync checkpoints.

---

## 7. Local Loopback Gateway (`127.0.0.1:11436`) & 3-Layer CLI/Skill

### 7.1 Gateway Routes
- `GET /v1/sessions/status`
- `POST /v1/sessions/sync`
- `GET /v1/sessions/digest?q=&node=&tool=&project=&days=&limit=&no_flush=` (L1)
- `GET /v1/sessions/search?q=&node=&tool=&project=&days=&limit=&no_flush=` (L1)
- `GET /v1/sessions/outline?id=<global_id>` (L2)
- `GET /v1/sessions/excerpt?id=<global_id>&from=<int>&to=<int>&max_chars=<int>` (L3)
- `GET /v1/sessions/handoff?id=<global_id>&last_turns=<int>` (L3 brief)

On `digest` and `search`, unless `no_flush=1`, the gateway performs a bounded concurrent flush (max 1.5s) before querying.

### 7.2 CLI (`prism-sessions`) & Skill (`ai-session-digest`)
- Installed to `~/.local/bin/prism-sessions` (`0o755`), invoking PrismKit with `--sessions-cli` (or argv[0] basename `prism-sessions`).
- Commands: `status`, `sync`, `digest`, `search`, `outline`, `excerpt`, `handoff`, `install-cli`, `install-skill`, `help` (all supporting `--json`).
- Falls back to direct `AISessionStore` + `AISessionAdapters` if the loopback gateway is not running.
- Skill installed to:
  - `~/.agents/skills/ai-session-digest/SKILL.md`
  - `~/.gemini/config/skills/ai-session-digest/SKILL.md`

---

## 8. Integration Notes (Wave 2)

`Sources/PrismKit/AISessions/` is self-contained. Wave 2 wires:
- `AppConfig.aiSessions: AISessionConfig` ↔ `AISessionConfigStore`
- `PrismKitMain` CLI flag dispatch (`AISessionCLI.isInvocation(CommandLine.arguments)`)
- `AppDelegate` lifecycle (`startIfNeeded()`, `shutdownSync()`)
- Settings / Window UI bound to `AISessionController.shared`
- `Resources/en.lproj/Localizable.strings` entries for `L("...")` keys
