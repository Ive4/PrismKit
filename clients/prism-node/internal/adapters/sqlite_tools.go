// SPDX-License-Identifier: MIT
package adapters

import (
	"encoding/json"
	"os"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/sqlitelite"
)

// parseSQLiteOrchestratorDB inspects T3 Code / Alma SQLite databases dynamically
// without hardcoding a single table schema version.
func parseSQLiteOrchestratorDB(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo) ([]protocol.CanonicalSession, error) {
	tables, err := sqlitelite.ListTables(dbPath)
	if err != nil {
		return nil, err
	}
	if len(tables) == 0 {
		return nil, nil
	}

	tableMap := make(map[string]sqlitelite.TableInfo, len(tables))
	for _, t := range tables {
		tableMap[strings.ToLower(t.Name)] = t
	}

	// Collect lookup metadata (T3 Code v2 projects & provider sessions).
	projectsByID := make(map[string]string)
	if ti, ok := tableMap["projection_projects"]; ok {
		if rows, rerr := sqlitelite.ReadTableRows(dbPath, ti.Name, 2000); rerr == nil {
			for _, r := range rows {
				pid := firstRowString(r, "project_id", "id")
				root := firstRowString(r, "workspace_root", "project_path", "path")
				if pid != "" && root != "" {
					projectsByID[pid] = root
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
		if rows, rerr := sqlitelite.ReadTableRows(dbPath, ti.Name, 5000); rerr == nil {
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

	// Collect messages grouped by thread/session ID across legacy T3, T3 v2, and Alma chat_messages.
	msgByThread := make(map[string][]protocol.CanonicalTurn)
	for _, name := range []string{"orchestration_v2_projection_messages", "messages", "chat_messages", "thread_messages", "turns"} {
		if ti, ok := tableMap[name]; ok {
			rows, rerr := sqlitelite.ReadTableRows(dbPath, ti.Name, 20000)
			if rerr != nil || len(rows) == 0 {
				continue
			}
			for _, r := range rows {
				tid := firstRowString(r, "thread_id", "threadId", "session_id", "sessionId", "conversation_id")
				if tid == "" {
					continue
				}
				role, txt := extractRowRoleAndText(r)
				if txt == "" {
					continue
				}
				ts := extractRowTimestampMs(r, info.ModTime().UnixMilli())
				turns := msgByThread[tid]
				if strings.Contains(role, "user") || strings.Contains(role, "human") {
					turns = append(turns, protocol.CanonicalTurn{
						TurnIndex:   len(turns) + 1,
						TimestampMs: ts,
						UserText:    SanitizeText(txt, true),
						ToolSummary: []string{},
					})
				} else {
					if len(turns) == 0 || turns[len(turns)-1].AssistantText != "" {
						turns = append(turns, protocol.CanonicalTurn{
							TurnIndex:     len(turns) + 1,
							TimestampMs:   ts,
							AssistantText: SanitizeText(txt, true),
							ToolSummary:   []string{},
						})
					} else {
						turns[len(turns)-1].AssistantText = SanitizeText(txt, true)
					}
				}
				msgByThread[tid] = turns
			}
			if len(msgByThread) > 0 {
				break
			}
		}
	}

	var sessions []protocol.CanonicalSession
	// Try thread/session metadata tables across T3 v2, Alma, and legacy schemas.
	for _, name := range []string{"orchestration_v2_projection_threads", "chat_threads", "threads", "sessions", "conversations", "projection_threads", "chats"} {
		ti, ok := tableMap[name]
		if !ok {
			continue
		}
		rows, rerr := sqlitelite.ReadTableRows(dbPath, ti.Name, 5000)
		if rerr != nil || len(rows) == 0 {
			continue
		}
		for _, r := range rows {
			if deleted := firstRowString(r, "deleted_at", "deletedAt"); deleted != "" {
				continue
			}
			rawID := firstRowString(r, "id", "thread_id", "threadId", "session_id", "sessionId")
			if rawID == "" {
				continue
			}
			title := firstRowString(r, "title", "name", "summary")
			projPath := firstRowString(r, "project_path", "projectPath", "cwd", "workspace", "workspace_path", "workspace_root", "repo_path")
			if projPath == "" {
				if pid := firstRowString(r, "project_id", "projectId"); pid != "" {
					projPath = projectsByID[pid]
				}
			}
			branch := firstRowString(r, "git_branch", "gitBranch", "branch")
			childID := firstRowString(r, "child_session_id", "childSessionId", "provider_session_id", "active_provider_thread_id", "external_id")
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
					}
				}
			}
			if ps, ok := providerByThread[rawID]; ok {
				if childID == "" && ps.sessionID != "" {
					childID = ps.sessionID
				}
				if model == "" && ps.model != "" {
					model = ps.model
				}
			}
			tsCreated := extractRowTimestampMsByKeys(r, info.ModTime().UnixMilli(), "created_at_ms", "createdAt", "created_at", "started_at")
			tsUpdated := extractRowTimestampMsByKeys(r, tsCreated, "updated_at_ms", "updatedAt", "updated_at", "last_message_at")

			turns := msgByThread[rawID]
			if childID != "" && len(turns) == 0 {
				turns = msgByThread[childID]
			}
			// Keep child ID hint inside raw_session_id? Better: if no explicit turn summary hint, add it in ToolSummary only if present.
			if childID != "" && len(turns) > 0 {
				turns[0].ToolSummary = append(turns[0].ToolSummary, "child_session:"+childID)
			}
			if len(turns) == 0 {
				if payload := firstRowString(r, "payload", "data", "messages", "content"); payload != "" {
					turns = parseEmbeddedTurns(payload, tsUpdated)
				}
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
			if len(sess.Turns) == 0 && sess.Title == rawID {
				continue
			}
			sess.NormalizeSlices()
			sessions = append(sessions, sess)
		}
		if len(sessions) > 0 {
			break
		}
	}

	return sessions, nil
}

// parseVSCodeStateDB reads Cursor / Windsurf ItemTable composer/chat entries read-only.
func parseVSCodeStateDB(dbPath, tool string, id *protocol.NodeIdentity, info os.FileInfo) ([]protocol.CanonicalSession, error) {
	rows, err := sqlitelite.ReadTableRows(dbPath, "ItemTable", 2000)
	if err != nil {
		return nil, err
	}
	var sessions []protocol.CanonicalSession
	mtimeMs := info.ModTime().UnixMilli()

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
				ts := extractTimestampMs(m)
				if ts == 0 {
					ts = mtimeMs
				}
				var turns []protocol.CanonicalTurn
				if conv, ok := m["conversation"].([]any); ok {
					turns = parseConversationArray(conv, ts)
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
	return sessions, nil
}

func parseEmbeddedTurns(raw string, fallbackTs int64) []protocol.CanonicalTurn {
	var arr []any
	if err := json.Unmarshal([]byte(raw), &arr); err == nil {
		return parseConversationArray(arr, fallbackTs)
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(raw), &obj); err == nil {
		if msgs, ok := obj["messages"].([]any); ok {
			return parseConversationArray(msgs, fallbackTs)
		}
	}
	return nil
}

func parseConversationArray(items []any, fallbackTs int64) []protocol.CanonicalTurn {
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
				UserText:    SanitizeText(txt, true),
				ToolSummary: []string{},
			})
		} else {
			if turns[len(turns)-1].AssistantText != "" {
				turns[len(turns)-1].AssistantText += "\n"
			}
			turns[len(turns)-1].AssistantText += SanitizeText(txt, true)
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
