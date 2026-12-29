// SPDX-License-Identifier: MIT
package adapters

import (
	"encoding/json"
	"net/url"
	"os"
	"sort"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/sqlitelite"
)

// parseSQLiteOrchestratorDB inspects T3 Code / Alma SQLite databases dynamically
// without hardcoding a single table schema version.
func parseSQLiteOrchestratorDB(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) ([]protocol.CanonicalSession, error) {
	return parseSQLiteOrchestratorDBIncremental(dbPath, tool, id, info, redactSecrets, nil)
}

func parseSQLiteOrchestratorDBIncremental(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool, existingUpdatedMs map[string]int64) ([]protocol.CanonicalSession, error) {
	db, openErr := sqlitelite.Open(dbPath)
	if db != nil {
		defer db.Close()
	}

	var tables []sqlitelite.TableInfo
	var err error
	if db != nil {
		tables, err = db.ListTables()
	}
	if db == nil || err != nil {
		tables, err = sqlitelite.ListTables(dbPath)
		if err != nil {
			return nil, err
		}
	}
	if len(tables) == 0 {
		return nil, nil
	}

	readRows := func(tableName string, limit int) ([]sqlitelite.Row, error) {
		if db != nil {
			rows, rerr := db.ReadTableRows(tableName, limit)
			if rerr == nil {
				return rows, nil
			}
		}
		return sqlitelite.ReadTableRows(dbPath, tableName, limit)
	}

	tableMap := make(map[string]sqlitelite.TableInfo, len(tables))
	for _, t := range tables {
		tableMap[strings.ToLower(t.Name)] = t
	}

	// Collect lookup metadata (T3 Code v2 projects, Alma workspaces, provider sessions/threads).
	projectsByID := make(map[string]string)
	if ti, ok := tableMap["projection_projects"]; ok {
		if rows, rerr := readRows(ti.Name, 2000); rerr == nil {
			for _, r := range rows {
				pid := firstRowString(r, "project_id", "id")
				root := firstRowString(r, "workspace_root", "project_path", "path")
				if pid != "" && root != "" {
					projectsByID[pid] = root
				}
			}
		}
	}
	type wsInfo struct {
		path   string
		branch string
	}
	workspacesByID := make(map[string]wsInfo)
	if ti, ok := tableMap["workspaces"]; ok {
		if rows, rerr := readRows(ti.Name, 2000); rerr == nil {
			for _, r := range rows {
				wid := firstRowString(r, "id", "workspace_id")
				wpath := firstRowString(r, "path", "workspace_root", "project_path")
				if wid != "" && wpath != "" {
					workspacesByID[wid] = wsInfo{
						path:   wpath,
						branch: firstRowString(r, "worktree_branch", "git_branch", "branch"),
					}
				}
			}
		}
	}
	type providerInfo struct {
		sessionID string
		model     string
	}
	providerByThread := make(map[string]providerInfo)
	if ti, ok := tableMap["orchestration_v2_projection_provider_sessions"]; ok {
		if rows, rerr := readRows(ti.Name, 5000); rerr == nil {
			for _, r := range rows {
				tid := firstRowString(r, "thread_id", "threadId")
				psid := firstRowString(r, "provider_session_id", "id")
				model := firstRowString(r, "model")
				if tid != "" {
					providerByThread[tid] = providerInfo{sessionID: psid, model: model}
				}
			}
		}
	}
	providerNativeByThread := make(map[string]string)
	if ti, ok := tableMap["orchestration_v2_projection_provider_threads"]; ok {
		if rows, rerr := readRows(ti.Name, 10000); rerr == nil {
			for _, r := range rows {
				tid := firstRowString(r, "thread_id", "threadId")
				ptid := firstRowString(r, "provider_thread_id", "id")
				if tid == "" {
					continue
				}
				if native := extractNativeThreadIDGo(ptid); native != "" && providerNativeByThread[tid] == "" {
					providerNativeByThread[tid] = native
				}
			}
		}
	}

	// Collect messages grouped by thread/session ID across legacy T3, T3 v2, and Alma chat_messages.
	type rawMsg struct {
		role string
		text string
		ts   int64
		idx  int
	}
	msgByThread := make(map[string][]rawMsg)
	for _, name := range []string{"orchestration_v2_projection_messages", "chat_messages", "messages", "thread_messages", "turns"} {
		if ti, ok := tableMap[name]; ok {
			rows, rerr := readRows(ti.Name, 50000)
			if rerr != nil || len(rows) == 0 {
				continue
			}
			for idx, r := range rows {
				tid := firstRowString(r, "thread_id", "threadId", "session_id", "sessionId", "conversation_id")
				if tid == "" {
					continue
				}
				role, txt := extractRowRoleAndText(r)
				if txt == "" {
					continue
				}
				ts := extractRowTimestampMs(r, 0)
				msgByThread[tid] = append(msgByThread[tid], rawMsg{role: role, text: txt, ts: ts, idx: idx})
			}
			if len(msgByThread) > 0 {
				break
			}
		}
	}

	buildTurns := func(raws []rawMsg, fallbackTs int64) []protocol.CanonicalTurn {
		sort.SliceStable(raws, func(i, j int) bool {
			ti, tj := raws[i].ts, raws[j].ts
			if ti == 0 {
				ti = 1<<62 - 1
			}
			if tj == 0 {
				tj = 1<<62 - 1
			}
			if ti != tj {
				return ti < tj
			}
			return raws[i].idx < raws[j].idx
		})
		var turns []protocol.CanonicalTurn
		for _, m := range raws {
			ts := m.ts
			if ts == 0 {
				ts = fallbackTs
			}
			if strings.Contains(m.role, "user") || strings.Contains(m.role, "human") {
				turns = append(turns, protocol.CanonicalTurn{
					TurnIndex:   len(turns) + 1,
					TimestampMs: ts,
					UserText:    SanitizeText(m.text, redactSecrets),
					ToolSummary: []string{},
				})
			} else {
				if len(turns) == 0 || turns[len(turns)-1].AssistantText != "" {
					turns = append(turns, protocol.CanonicalTurn{
						TurnIndex:     len(turns) + 1,
						TimestampMs:   ts,
						AssistantText: SanitizeText(m.text, redactSecrets),
						ToolSummary:   []string{},
					})
				} else {
					turns[len(turns)-1].AssistantText = SanitizeText(m.text, redactSecrets)
				}
			}
		}
		return turns
	}

	var sessions []protocol.CanonicalSession
	// Try thread/session metadata tables across T3 v2, Alma, and legacy schemas.
	for _, name := range []string{"orchestration_v2_projection_threads", "chat_threads", "threads", "sessions", "conversations", "projection_threads", "chats"} {
		ti, ok := tableMap[name]
		if !ok {
			continue
		}
		rows, rerr := readRows(ti.Name, 10000)
		if rerr != nil || len(rows) == 0 {
			continue
		}
		skippedByWatermark := 0
		for _, r := range rows {
			if deleted := firstRowString(r, "deleted_at", "deletedAt"); deleted != "" {
				continue
			}
			if inc := strings.ToLower(firstRowString(r, "is_incognito")); inc == "1" || inc == "true" {
				continue
			}
			rawID := firstRowString(r, "id", "thread_id", "threadId", "session_id", "sessionId")
			if rawID == "" {
				continue
			}
			title := firstRowString(r, "title", "name", "summary")
			projPath := firstRowString(r, "project_path", "projectPath", "cwd", "workspace", "workspace_path", "workspace_root", "repo_path")
			branch := firstRowString(r, "git_branch", "gitBranch", "branch")
			if projPath == "" {
				if pid := firstRowString(r, "project_id", "projectId"); pid != "" {
					projPath = projectsByID[pid]
				}
			}
			if wid := firstRowString(r, "workspace_id", "workspaceId"); wid != "" {
				if ws, ok := workspacesByID[wid]; ok {
					if projPath == "" {
						projPath = ws.path
					}
					if branch == "" {
						branch = ws.branch
					}
				}
			}
			childID := firstRowString(r, "child_session_id", "childSessionId", "provider_session_id", "external_id")
			if childID == "" {
				if act := firstRowString(r, "active_provider_thread_id"); act != "" {
					childID = extractNativeThreadIDGo(act)
				}
			}
			model := firstRowString(r, "model", "model_name")

			if pj := firstRowString(r, "payload_json", "metadata"); strings.HasPrefix(pj, "{") {
				var pobj map[string]any
				if err := json.Unmarshal([]byte(pj), &pobj); err == nil {
					if projPath == "" {
						projPath = firstString(pobj, "worktreePath", "workspace_root", "projectPath", "project_path", "cwd")
					}
					if branch == "" {
						branch = firstString(pobj, "branch", "gitBranch")
					}
					if model == "" {
						model = firstString(pobj, "model")
						if model == "" {
							if ms, ok := pobj["modelSelection"].(map[string]any); ok {
								model = firstString(ms, "model")
							}
						}
					}
				}
			}
			if childID == "" {
				childID = providerNativeByThread[rawID]
			}
			if ps, ok := providerByThread[rawID]; ok {
				if childID == "" && ps.sessionID != "" && !strings.HasPrefix(strings.ToLower(ps.sessionID), "provider-session:") {
					childID = ps.sessionID
				}
				if model == "" && ps.model != "" {
					model = ps.model
				}
			}
			tsCreated := extractRowTimestampMsByKeys(r, info.ModTime().UnixMilli(), "created_at_ms", "createdAt", "created_at", "started_at")
			explicitUpdated := extractRowTimestampMsByKeys(r, 0, "updated_at_ms", "updatedAt", "updated_at", "last_message_at")
			tsUpdated := explicitUpdated
			if tsUpdated == 0 {
				tsUpdated = tsCreated
			}
			// Layer 3 watermark skip: when the row carries an explicit updated timestamp
			// that has not advanced past the stored session, skip rebuilding turns.
			globalID := id.NodeID + ":" + tool + ":" + rawID
			if explicitUpdated > 0 && len(existingUpdatedMs) > 0 {
				if prev, ok := existingUpdatedMs[globalID]; ok && prev > 0 && explicitUpdated <= prev {
					skippedByWatermark++
					continue
				}
			}

			var turns []protocol.CanonicalTurn
			if raws := msgByThread[rawID]; len(raws) > 0 {
				turns = buildTurns(raws, tsUpdated)
			}
			if childID != "" && len(turns) == 0 {
				if raws := msgByThread[childID]; len(raws) > 0 {
					turns = buildTurns(raws, tsUpdated)
				}
			}
			if len(turns) == 0 {
				if payload := firstRowString(r, "payload", "data", "messages", "content"); payload != "" {
					turns = parseEmbeddedTurns(payload, tsUpdated, redactSecrets)
				}
			}
			if len(turns) == 0 {
				continue
			}
			if childID != "" {
				turns[0].ToolSummary = append(turns[0].ToolSummary, "child_session:"+childID)
			}

			sess := protocol.CanonicalSession{
				GlobalID:     id.NodeID + ":" + tool + ":" + rawID,
				RawSessionID: rawID,
				NodeID:       id.NodeID,
				NodeName:     id.NodeName,
				Platform:     id.Platform,
				Tool:         tool,
				ProjectPath:  projPath,
				ProjectName:  projectNameFromPath(projPath),
				GitBranch:    branch,
				Title:        title,
				Models:       []string{},
				TouchedFiles: []string{},
				StartedAtMs:  tsCreated,
				UpdatedAtMs:  tsUpdated,
				TurnCount:    len(turns),
				Turns:        turns,
			}
			if model != "" {
				sess.Models = append(sess.Models, model)
			}
			if sess.Title == "" {
				sess.Title = deriveTitleFromTurns(sess.Turns, rawID)
			}
			sess.NormalizeSlices()
			sessions = append(sessions, sess)
		}
		if len(sessions) > 0 || skippedByWatermark > 0 {
			break
		}
	}

	if openErr != nil && db == nil {
		// Unused branch kept clear; openErr was already handled by ListTables fallback.
		_ = openErr
	}
	return sessions, nil
}

// parseVSCodeStateDB reads Cursor / Windsurf ItemTable and cursorDiskKV composer/chat entries read-only.
func parseVSCodeStateDB(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) ([]protocol.CanonicalSession, error) {
	return parseVSCodeStateDBIncremental(dbPath, tool, id, info, redactSecrets, nil)
}

func parseVSCodeStateDBIncremental(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool, existingUpdatedMs map[string]int64) ([]protocol.CanonicalSession, error) {
	var sessions []protocol.CanonicalSession
	mtimeMs := info.ModTime().UnixMilli()

	db, _ := sqlitelite.Open(dbPath)
	if db != nil {
		defer db.Close()
	}

	tableMap := make(map[string]sqlitelite.TableInfo)
	if db != nil {
		if tables, err := db.ListTables(); err == nil {
			for _, t := range tables {
				tableMap[strings.ToLower(t.Name)] = t
			}
		}
	}
	readRows := func(tableName string, limit int) ([]sqlitelite.Row, error) {
		if db != nil {
			ti, ok := tableMap[strings.ToLower(tableName)]
			if len(tableMap) > 0 && !ok {
				return nil, nil
			}
			name := tableName
			if ok {
				name = ti.Name
			}
			rows, rerr := db.ReadTableRows(name, limit)
			if rerr == nil {
				return rows, nil
			}
		}
		return sqlitelite.ReadTableRows(dbPath, tableName, limit)
	}

	if rows, err := readRows("ItemTable", 2000); err == nil {
		for _, r := range rows {
			key := r.String("key")
			if !strings.Contains(key, "composer") && !strings.Contains(key, "aichat.chatdata") && !strings.Contains(key, "chat.ChatSessionStore") {
				continue
			}
			val := r.String("value")
			if len(val) < 10 || (val[0] != '{' && val[0] != '[') {
				continue
			}
			var parsed map[string]any
			if err := json.Unmarshal([]byte(val), &parsed); err != nil {
				continue
			}
			for _, arrKey := range []string{"allComposers", "composers", "tabs"} {
				items, ok := parsed[arrKey].([]any)
				if !ok {
					continue
				}
				for _, it := range items {
					m, ok := it.(map[string]any)
					if !ok {
						continue
					}
					rawID := firstString(m, "composerId", "tabId", "id")
					if rawID == "" {
						continue
					}
					title := firstString(m, "name", "chatTitle", "title")
					explicitTs := extractTimestampMs(m)
					if explicitTs > 0 && len(existingUpdatedMs) > 0 {
						gid := id.NodeID + ":" + tool + ":" + rawID
						if prev, ok := existingUpdatedMs[gid]; ok && prev > 0 && explicitTs <= prev {
							continue
						}
					}
					ts := explicitTs
					if ts == 0 {
						ts = mtimeMs
					}
					var turns []protocol.CanonicalTurn
					if conv, ok := m["conversation"].([]any); ok {
						turns = parseConversationArray(conv, ts, redactSecrets)
					} else if bubbles, ok := m["bubbles"].([]any); ok {
						turns = parseConversationArray(bubbles, ts, redactSecrets)
					}
					if title == "" && len(turns) == 0 {
						continue
					}
					if title == "" {
						title = deriveTitleFromTurns(turns, rawID)
					}
					sess := protocol.CanonicalSession{
						GlobalID:     id.NodeID + ":" + tool + ":" + rawID,
						RawSessionID: rawID,
						NodeID:       id.NodeID,
						NodeName:     id.NodeName,
						Platform:     id.Platform,
						Tool:         tool,
						Title:        title,
						Models:       []string{},
						TouchedFiles: []string{},
						StartedAtMs:  ts,
						UpdatedAtMs:  ts,
						TurnCount:    len(turns),
						Turns:        turns,
					}
					sess.NormalizeSlices()
					sessions = append(sessions, sess)
				}
			}
		}
	}

	if kvRows, err := readRows("cursorDiskKV", 20000); err == nil && len(kvRows) > 0 {
		type kvMeta struct {
			title   string
			ts      int64
			bubbles []string
		}
		type kvBubble struct {
			role string
			text string
			ts   int64
		}
		composers := make(map[string]kvMeta)
		bubblesByID := make(map[string]kvBubble)
		for _, r := range kvRows {
			key := r.String("key")
			val := r.String("value")
			if !strings.HasPrefix(val, "{") {
				continue
			}
			if strings.HasPrefix(key, "composerData:") {
				var obj map[string]any
				if json.Unmarshal([]byte(val), &obj) != nil {
					continue
				}
				cid := strings.TrimPrefix(key, "composerData:")
				title := firstString(obj, "name", "title")
				if title == "" {
					title = cid
				}
				ts := extractTimestampMs(obj)
				var ids []string
				if headers, ok := obj["fullConversationHeadersOnly"].([]any); ok {
					for _, h := range headers {
						if hm, ok := h.(map[string]any); ok {
							if bid := firstString(hm, "bubbleId"); bid != "" {
								ids = append(ids, bid)
							}
						}
					}
				}
				composers[cid] = kvMeta{title: title, ts: ts, bubbles: ids}
			} else if strings.HasPrefix(key, "bubbleId:") {
				var obj map[string]any
				if json.Unmarshal([]byte(val), &obj) != nil {
					continue
				}
				parts := strings.Split(key, ":")
				bid := parts[len(parts)-1]
				role := "assistant"
				if tFloat, ok := obj["type"].(float64); ok && int(tFloat) == 1 {
					role = "user"
				} else if strings.EqualFold(firstString(obj, "role"), "user") {
					role = "user"
				}
				text := extractMessageText(obj)
				ts := extractTimestampMs(obj)
				if bid != "" && text != "" {
					bubblesByID[bid] = kvBubble{role: role, text: text, ts: ts}
				}
			}
		}
		for cid, meta := range composers {
			maxTs := meta.ts
			for _, bid := range meta.bubbles {
				if b, ok := bubblesByID[bid]; ok && b.ts > maxTs {
					maxTs = b.ts
				}
			}
			if maxTs > 0 && len(existingUpdatedMs) > 0 {
				gid := id.NodeID + ":" + tool + ":" + cid
				if prev, ok := existingUpdatedMs[gid]; ok && prev > 0 && maxTs <= prev {
					continue
				}
			}
			var items []any
			for _, bid := range meta.bubbles {
				if b, ok := bubblesByID[bid]; ok {
					items = append(items, map[string]any{
						"role":      b.role,
						"text":      b.text,
						"timestamp": b.ts,
					})
				}
			}
			turns := parseConversationArray(items, mtimeMs, redactSecrets)
			if len(turns) == 0 {
				continue
			}
			started := meta.ts
			if started == 0 {
				started = turns[0].TimestampMs
			}
			updated := turns[len(turns)-1].TimestampMs
			if updated == 0 {
				updated = started
			}
			sess := protocol.CanonicalSession{
				GlobalID:     id.NodeID + ":" + tool + ":" + cid,
				RawSessionID: cid,
				NodeID:       id.NodeID,
				NodeName:     id.NodeName,
				Platform:     id.Platform,
				Tool:         tool,
				Title:        meta.title,
				Models:       []string{},
				TouchedFiles: []string{},
				StartedAtMs:  started,
				UpdatedAtMs:  updated,
				TurnCount:    len(turns),
				Turns:        turns,
			}
			sess.NormalizeSlices()
			sessions = append(sessions, sess)
		}
	}
	return sessions, nil
}

func parseEmbeddedTurns(raw string, fallbackTs int64, redactSecrets bool) []protocol.CanonicalTurn {
	var arr []any
	if err := json.Unmarshal([]byte(raw), &arr); err == nil {
		return parseConversationArray(arr, fallbackTs, redactSecrets)
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(raw), &obj); err == nil {
		if msgs, ok := obj["messages"].([]any); ok {
			return parseConversationArray(msgs, fallbackTs, redactSecrets)
		}
	}
	return nil
}

func parseConversationArray(items []any, fallbackTs int64, redactSecrets bool) []protocol.CanonicalTurn {
	var turns []protocol.CanonicalTurn
	for _, it := range items {
		m, ok := it.(map[string]any)
		if !ok {
			continue
		}
		txt := extractMessageText(m)
		if txt == "" {
			continue
		}
		ts := extractTimestampMs(m)
		if ts == 0 {
			ts = fallbackTs
		}
		role := extractRole(m)
		if role == "user" || len(turns) == 0 {
			turns = append(turns, protocol.CanonicalTurn{
				TurnIndex:   len(turns) + 1,
				TimestampMs: ts,
				UserText:    SanitizeText(txt, redactSecrets),
				ToolSummary: []string{},
			})
		} else {
			if turns[len(turns)-1].AssistantText != "" {
				turns[len(turns)-1].AssistantText += "\n"
			}
			turns[len(turns)-1].AssistantText += SanitizeText(txt, redactSecrets)
		}
	}
	return turns
}

func firstRowString(r sqlitelite.Row, keys ...string) string {
	for _, k := range keys {
		if s := strings.TrimSpace(r.String(k)); s != "" {
			return s
		}
	}
	return ""
}

func extractRowRoleAndText(r sqlitelite.Row) (string, string) {
	role := strings.ToLower(firstRowString(r, "role", "sender", "author", "type"))
	for _, k := range []string{"content", "text", "body", "message", "payload_json", "search_text"} {
		s := strings.TrimSpace(r.String(k))
		if s == "" {
			continue
		}
		if strings.HasPrefix(s, "{") || strings.HasPrefix(s, "[") {
			var v any
			if err := json.Unmarshal([]byte(s), &v); err == nil {
				if m, ok := v.(map[string]any); ok {
					if r2 := strings.ToLower(firstString(m, "role", "sender")); r2 != "" {
						role = r2
					}
				}
				if extracted := extractContentValue(v); extracted != "" {
					return role, extracted
				}
				continue
			}
		}
		return role, s
	}
	return role, ""
}

func extractRowText(r sqlitelite.Row) string {
	_, txt := extractRowRoleAndText(r)
	return txt
}

func extractRowTimestampMs(r sqlitelite.Row, fallback int64) int64 {
	return extractRowTimestampMsByKeys(r, fallback, "timestamp_ms", "timestamp", "created_at_ms", "createdAt", "created_at", "updated_at_ms", "updatedAt")
}

func extractRowTimestampMsByKeys(r sqlitelite.Row, fallback int64, keys ...string) int64 {
	for _, k := range keys {
		if v, ok := r[k]; ok && v != nil {
			if ms := parseAnyTimestampMs(v); ms > 0 {
				return ms
			}
		}
	}
	return fallback
}

func extractNativeThreadIDGo(raw string) string {
	idx := strings.Index(raw, "native-thread:")
	if idx < 0 {
		return ""
	}
	suffix := strings.TrimSpace(raw[idx+len("native-thread:"):])
	if decoded, err := url.PathUnescape(suffix); err == nil {
		suffix = decoded
	}
	if suffix == "" || strings.HasPrefix(strings.ToLower(suffix), "pending") {
		return ""
	}
	return suffix
}
