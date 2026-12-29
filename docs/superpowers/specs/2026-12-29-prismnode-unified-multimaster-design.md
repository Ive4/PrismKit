# PrismNode Unified Multi-Master Engine & macOS Thin Shell — Design Spec

**Date:** 2026-12-29  
**Protocol:** `PrismSessionSync v1` (backward-compatible Multi-Master relay extensions)  
**Scope:** Unifying macOS, Windows, and Linux AI Sessions Hub into a single pure-Go (`CGO_ENABLED=0`) `prism-node` core engine with 3 role modes (`node`, `master`, `multi_master`), loop-free origin-tracked multi-master sync, persistent pure-Go SQLite WAL+FTS5+CJK storage (`hub.sqlite`), loopback HTTP gateway (`127.0.0.1:11436`), cross-platform CLI/Skill (`prism-sessions` / `ai-session-digest`), and a lightweight macOS `PrismKit.app` thin shell.

---

## 1. Motivation & Unified Architecture

Previously, PrismKit maintained two divergent implementations of the AI Sessions Hub:
1. A native Swift engine + SwiftUI workbench inside `PrismKit.app` (macOS only), and
2. A Go worker-only daemon + Gio UI inside `clients/prism-node/` (Windows/Linux/macOS).

This split caused duplicated adapter logic, feature drift (Windows/Linux lacked Master Hub, SQLite FTS5 indexing, loopback gateway, and CLI/Skill), and prevented peer-to-peer multi-master topologies where two workstations both serve and pull sessions from each other.

### Single Source of Truth

`clients/prism-node` (pure Go, `CGO_ENABLED=0`) becomes the **single cross-platform engine** across macOS, Windows, and Linux:

```text
                    +-------------------------------------------+
                    |        prism-node (Pure Go, CGO=0)        |
                    |                                           |
                    |  internal/config     (NodeConfig, roles)  |
                    |  internal/protocol   (Ed25519, HTTP/UDP)  |
                    |  internal/adapters   (14 tool scanners)   |
                    |  internal/store      (SQLite WAL+FTS5)    |
                    |  internal/gateway    (127.0.0.1:11436)    |
                    |  internal/skill      (CLI & SKILL.md)     |
                    |  internal/hub        (Unified Hub engine) |
                    +---------------------+---------------------+
                                          |
          +-------------------------------+-------------------------------+
          |                               |                               |
  cmd/prism-node                  clients/prism-node/ui           PrismKit.app (macOS)
  Headless daemon &               Cross-platform desktop          Ultra-thin Swift shell:
  `prism-sessions` CLI            Workbench + Tray (Gio)          - Hosts bundled Helpers
                                                                  - Loopback HTTP client
                                                                  - Native Settings panel
```

All platforms compile with `CGO_ENABLED=0` using `modernc.org/sqlite`, enabling single-command cross-compilation for `darwin/arm64`, `darwin/amd64`, `windows/amd64`, `linux/amd64`, and `linux/arm64`.

---

## 2. Three Role Modes

Every `prism-node` instance runs under a configured `role_mode` (persisted in `config.json`):

| Role Mode | Value | Worker HTTP (`:37225`) & UDP Beacon (`:37226`) | Loopback Gateway (`127.0.0.1:11436`) | Remote Sync & Opt-in Discovery | Relay Remote Sessions |
| --- | --- | :---: | :---: | :---: | :---: |
| **Node (Worker)** | `node` | Active | Disabled | Disabled | No |
| **Master** | `master` | Disabled | Active | Active | No |
| **Multi-Master** | `multi_master` | Active | Active | Active | Configurable (`relay_remote_sessions`, default `true`) |

### Backward Compatibility
- Existing `prism-node` configs without `role_mode` default to `node` so existing headless/Windows worker setups keep their exact security posture until opted into `master` or `multi_master`.
- Legacy macOS `AISessionRoleMode` values migrate cleanly: `master_hub` → `multi_master`, `worker_node` → `node`.
- A single Ed25519 keypair in `node_identity.json` serves as the unified node/master identity across all three modes, preserving existing paired master/node relationships.

---

## 3. Persistent Pure-Go SQLite Store (`hub.sqlite`)

Database path: `<data-dir>/hub.sqlite` (SQLite WAL mode, `PRAGMA synchronous = NORMAL`, `PRAGMA foreign_keys = ON`).

### Schema Highlights
- `sessions`: Canonical session metadata plus two multi-master tracking columns:
  - `synced_at_ms INTEGER NOT NULL`: local monotonic write timestamp bumped **only** when a session is inserted or its content/freshness genuinely changes.
  - `origin_via_node_id TEXT NOT NULL DEFAULT ''`: immediate peer `node_id` from which this row was last received (empty string `''` for locally scanned sessions).
- `session_turns`: `(global_id, turn_index)` PK, sanitized `user_text`, `assistant_text`, and `tool_summary_json`, cascading on session delete.
- `sessions_fts`: `fts5(global_id UNINDEXED, title, project_name, content, tokenize='unicode61')`.
  - Both indexing and query building expand CJK runs (Han, Hiragana, Katakana, Hangul) into overlapping bigrams while keeping Latin/ASCII words intact.
  - Single-character CJK queries and empty-FTS fallbacks degrade gracefully to escaped `LIKE` matching across metadata and turn text.
- `scan_cursors`: Incremental local file tracking `(path, mtime_ms, size_bytes, last_offset, updated_at_ms)`.
- `node_cursors`: Remote peer sync checkpoints `(node_id, last_cursor_ms, last_synced_at_ms, cached_session_count)`.

### Monotonic Upsert & Anti-Loop Convergence

`UpsertSessions(sessions, viaNodeID)` enforces strict freshness invariants:
1. If `global_id` does not exist → insert row, turns, and FTS5 entry; set `synced_at_ms = nowMs` and `origin_via_node_id = viaNodeID`.
2. If `global_id` exists → compare incoming `(updated_at_ms, turn_count)` against stored row:
   - If incoming is **strictly stale** (`incoming.updated_at_ms < stored.updated_at_ms`, or equal timestamp with fewer turns/less content) → **skip without modifying `synced_at_ms`**.
   - If incoming is **identical** (same `updated_at_ms`, `turn_count`, `title`, and content fingerprint) → **no-op, do NOT bump `synced_at_ms`**.
   - Only when incoming is genuinely newer or richer → update row/turns/FTS5, set `origin_via_node_id = viaNodeID`, and bump `synced_at_ms = max(nowMs, previousMaxSyncedAtMs + 1)`.

Because `synced_at_ms` never advances on no-op or stale writes, cyclic topologies converge in bounded steps with **zero echo loops**.

---

## 4. Multi-Master Relay Protocol (`PrismSessionSync v1` Extensions)

All extensions are optional query parameters and optional JSON fields, maintaining 100% wire compatibility with existing v1 workers and masters.

### 4.1 Extended `GET /v1/health`
Adds two optional fields:
```json
{
  "ok": true,
  "proto": 1,
  "node_id": "...",
  "node_name": "...",
  "platform": "windows",
  "pub_key": "...",
  "fp": "...",
  "pairing_open": false,
  "role_mode": "multi_master",
  "relay_enabled": true
}
```

### 4.2 Extended `GET /v1/sessions/changes`
Query parameters:
- `since=<cursor_ms>` (int64)
- `limit=<int>` (default 50, clamped 1..200)
- `include_remote=1` (optional; honored only when server has `role_mode == "multi_master"` and `relay_enabled == true`)
- `exclude_node=<requester_node_id>` (optional; requester passes its own `node_id`)

Server filtering rules when `include_remote=1` is honored:
- Select rows where `synced_at_ms > since` (ordered by `synced_at_ms ASC, global_id ASC`, with tie-safe cursor advancement).
- Exclude rows whose `node_id == exclude_node` (never echo a peer's own sessions back to it).
- Exclude rows whose `origin_via_node_id == exclude_node` (never bounce relayed sessions back to the hop that delivered them).
- When `include_remote` is omitted or relay is disabled, serve only local sessions (`node_id == localNodeID`).

### 4.3 Transitive Convergence Example (`Worker C -> Master A <-> Master B`)
1. Worker C produces session `C:codex:s1`.
2. Master A pulls from Worker C (`include_remote=0`) → stores `C:codex:s1` with `origin_via_node_id = C`, `synced_at_ms = t1`.
3. Master B pulls from Master A (`include_remote=1&exclude_node=B`) → receives `C:codex:s1`, stores it with `origin_via_node_id = A`, `synced_at_ms = t2`.
4. Master A pulls from Master B (`include_remote=1&exclude_node=A`) → Master B filters out `C:codex:s1` because `origin_via_node_id == A`! Even if reached via another peer D (`C -> A -> B -> D -> A`), Master A's monotonic `UpsertSessions` sees identical `(updated_at_ms, turn_count)` and performs a no-op without advancing `synced_at_ms`.

---

## 5. Sync Modes & Opt-In Discovery

### 5.1 Sync Modes (`sync_mode`)
- `incremental_mirror` (default): Periodically (every `auto_sync_interval_minutes`, default 15) and on demand, pulls incremental pages from each enabled `PairedNode` via `GET /v1/sessions/changes`, sanitizes turns when `redact_secrets` is enabled, upserts into `hub.sqlite`, and persists `node_cursors` + `PairedNode` sync metadata.
- `live_query_only`: Keeps only local sessions in `hub.sqlite`; remote nodes are health-checked on sync, queried concurrently with a 1.5s budget during `digest`/`search`, and fetched on demand via `/v1/sessions/detail` for `outline`/`excerpt`/`handoff`.

### 5.2 Opt-In Peer Discovery (`DiscoveryClient`)
- Follows a strict Bluetooth-style model: **zero UDP sockets, zero Tailscale probes, and zero goroutines when stopped**.
- When explicitly started by the user/UI in `master` or `multi_master` mode:
  - Sends UDP `:37226` `prism-node-probe` broadcasts and collects `prism-node-beacon` packets.
  - Queries `tailscale status --json` and probes online peers' `/v1/health` endpoints.
  - Deduplicates candidates by `node_id` / `host:port` and excludes the local node's own `node_id`.
- Calling `Stop()` immediately closes the UDP socket and cancels all probe goroutines.

---

## 6. Loopback HTTP Gateway (`127.0.0.1:11436`)

Active in `master` and `multi_master` modes when `gateway_enabled` is true. Strictly binds `127.0.0.1:<gateway_port>`, verifies `RemoteAddr` is loopback on every request (`403` otherwise), and blocks cross-origin browser `POST` requests (`Origin: http://...` or `https://...` → `403`).

### 6.1 Session Endpoints (3-Layer Progressive Disclosure)
| Method & Path | Description |
| --- | --- |
| `GET /v1/sessions/status` | Hub runtime status, role/sync mode, gateway/worker ports, total/local/paired counts, per-tool counts & stats. |
| `POST /v1/sessions/sync` | Triggers local scan + remote node sync (`?full=1` forces full local rescan). |
| `GET /v1/sessions/digest` | L1 search & ranked summary (~140-char snippets). Query: `q`, `node`, `tool`, `project`, `days`, `limit`, `no_flush`. Performs bounded 1.5s concurrent flush unless `no_flush=1`. |
| `GET /v1/sessions/search` | Alias of `/v1/sessions/digest`. |
| `GET /v1/sessions/outline?id=<gid>` | L2 per-turn previews (120/160 chars), tool counts, approx chars, models, and touched files. |
| `GET /v1/sessions/excerpt?id=<gid>&from=&to=&max_chars=` | L3 exact turn range with character budget truncation. |
| `GET /v1/sessions/handoff?id=<gid>&last_turns=` | L3 structured Markdown continuation brief (`{ "ok": true, "global_id", "markdown" }`). |

### 6.2 Control Endpoints (Thin Shell & Desktop UI Coordination)
| Method & Path | Description |
| --- | --- |
| `GET /v1/control/health` | Returns `{ "ok": true, "pid": <int>, "role_mode": "...", "ui_capable": <bool>, "gateway_port": <int> }`. |
| `POST /v1/control/open-ui` | Invokes the host's `OnOpenUI` callback to bring up or focus the workbench window (`501` if headless). |
| `POST /v1/control/shutdown` | Invokes the host's `OnShutdown` callback for graceful daemon termination. |

---

## 7. Cross-Platform CLI (`prism-sessions`) & Skill (`ai-session-digest`)

### 7.1 CLI Invocation & Fallback
- `prism-node` detects both argv[0] basename `prism-sessions` (or `prism-sessions.exe`) and `prism-node sessions <subcmd>`, plus top-level aliases (`status`, `sync`, `digest`, `search`, `outline`, `excerpt`, `handoff`, `install-cli`, `install-skill`, `nodes`, `mode`, `daemon`).
- All session commands support `--json`.
- **Gateway-first execution:** Attempts `http://127.0.0.1:<gateway_port>` first for instant zero-cold-start responses; if the daemon is not running, transparently falls back to opening `hub.sqlite` + local incremental scanning directly.

### 7.2 Installer Paths (`internal/skill`)
- **CLI Wrapper:**
  - macOS / Linux: `~/.local/bin/prism-sessions` (`0755` POSIX shell wrapper executing `'<prism-node-bin>' sessions "$@"`).
  - Windows: `%LOCALAPPDATA%\PrismNode\bin\prism-sessions.cmd` (and additionally `~/.local/bin/prism-sessions.cmd` when `~/.local/bin` already exists), executing `"<prism-node-bin>" sessions %*`.
- **Agent Skill (`ai-session-digest`):**
  - `~/.agents/skills/ai-session-digest/SKILL.md`
  - `~/.gemini/config/skills/ai-session-digest/SKILL.md`

---

## 8. macOS `PrismKit.app` Thin Shell Architecture

`PrismKit.app` drops its duplicated Swift session engine, SQLite wrapper, and SwiftUI workbench/device-manager windows in favor of hosting the unified Go engine:
- **Bundled Helpers:** `scripts/build-app.sh` builds `prism-node` (and optionally `prism-node-ui`) with `CGO_ENABLED=0` into `PrismKit.app/Contents/Helpers/` and codesigns helpers inside-out before signing the app bundle.
- **Process Host (`AISessionShellController`):** Launches `prism-node daemon --role <roleMode> --gateway-port <port>` (or `prism-node-ui --daemon --managed-by-prismkit` when bundled) as a managed child process, monitors status via `GET /v1/sessions/status`, opens the workbench via `POST /v1/control/open-ui`, triggers sync via `POST /v1/sessions/sync`, delegates CLI calls (`--sessions-cli` / `prism-sessions`) to the bundled `prism-node` binary, and cleanly terminates the child on disable or app quit.
- **Settings UI (`AISessionSettingsView`):** Compact native SwiftUI panel with enable toggle, role mode picker (`Node` / `Master` / `Multi-Master`), global shortcut recorder, live daemon status card, and quick actions (Open Workbench, Sync Now, Install CLI & Skill, Open Data Directory, Restart Core Service).
