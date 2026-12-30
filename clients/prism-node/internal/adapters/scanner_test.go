// SPDX-License-Identifier: MIT
package adapters

import (
	"database/sql"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/sqlitelite"
)

func testIdentity() *protocol.NodeIdentity {
	return &protocol.NodeIdentity{
		NodeID:   "0123456789abcdef0123456789abcdef",
		NodeName: "test-node",
		Platform: protocol.CanonicalPlatform(),
	}
}

func TestSecretRedactionAndNoiseCollapse(t *testing.T) {
	raw := strings.Join([]string{
		"OpenAI: sk-1234567890abcdefghijklmnop",
		"GitHub: ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ1234",
		"Fine: github_pat_1234567890abcdefghij_klmnop",
		"AWS: AKIAIOSFODNN7EXAMPLE",
		"Slack: xoxb-123456789012-123456789012-abcdef",
		"Auth: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.abc123",
		`api_key="super_secret_value_1234567890"`,
		`password=my_very_long_password_12345`,
		"<SYSTEM_MESSAGE>hidden internal prompt payload</SYSTEM_MESSAGE>",
		"data:image/png;base64," + strings.Repeat("AAAA", 40),
	}, "\n")

	out := SanitizeText(raw, true)

	for _, leaked := range []string{
		"1234567890abcdefghijklmnop",
		"ABCDEFGHIJKLMNOPQRSTUVWXYZ1234",
		"github_pat_1234567890",
		"IOSFODNN7EXAMPLE",
		"123456789012-123456789012",
		"eyJhbGciOiJIUzI1NiIs",
		"super_secret_value_1234567890",
		"my_very_long_password_12345",
		"hidden internal prompt payload",
		"AAAAAAAAAAAAAAAAAAAA",
	} {
		if strings.Contains(out, leaked) {
			t.Errorf("expected %q to be redacted/collapsed, got:\n%s", leaked, out)
		}
	}
	if !strings.Contains(out, "***REDACTED***") {
		t.Errorf("expected ***REDACTED*** marker in output")
	}
	if !strings.Contains(out, "[Tool output collapsed:") {
		t.Errorf("expected collapsed marker in output")
	}
}

func TestPureGoSQLiteReaderWithOverflowInteriorAndWAL(t *testing.T) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		t.Skip("sqlite3 binary not available")
	}

	dir := t.TempDir()
	dbPath := filepath.Join(dir, "statev2.sqlite")

	// Build a real SQLite DB with WAL mode, INTEGER PRIMARY KEY, >150 rows (interior B-tree pages),
	// and a large payload (>9000 bytes) that spans multiple overflow pages.
	var sql strings.Builder
	sql.WriteString("PRAGMA page_size = 4096;\n")
	sql.WriteString("PRAGMA journal_mode = WAL;\n")
	sql.WriteString("CREATE TABLE threads (id INTEGER PRIMARY KEY, title TEXT, body TEXT);\n")
	sql.WriteString("BEGIN;\n")
	bigText := strings.Repeat("overflow-data-0123456789-", 400) // 10,000 bytes
	sql.WriteString(fmt.Sprintf("INSERT INTO threads (id, title, body) VALUES (1, 'big-row', '%s');\n", bigText))
	for i := 2; i <= 180; i++ {
		sql.WriteString(fmt.Sprintf("INSERT INTO threads (id, title, body) VALUES (%d, 'thread-%d', 'payload-%s-%d');\n",
			i, i, strings.Repeat("x", 120), i))
	}
	sql.WriteString("COMMIT;\n")

	cmd := exec.Command(sqliteBin, dbPath)
	cmd.Stdin = strings.NewReader(sql.String())
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3 setup failed: %v\n%s", err, string(out))
	}

	// Verify pure-Go schema inspection
	tables, err := sqlitelite.ListTablesPureGo(dbPath)
	if err != nil {
		t.Fatalf("ListTablesPureGo failed: %v", err)
	}
	if len(tables) != 1 || tables[0].Name != "threads" {
		t.Fatalf("unexpected tables: %+v", tables)
	}

	// Verify pure-Go B-tree + overflow + WAL overlay row read
	rows, err := sqlitelite.ReadTableRowsPureGo(dbPath, "threads", 0)
	if err != nil {
		t.Fatalf("ReadTableRowsPureGo failed: %v", err)
	}
	if len(rows) != 180 {
		t.Fatalf("expected 180 rows, got %d", len(rows))
	}
	if idVal, ok := rows[0].Int64("id"); !ok || idVal != 1 {
		t.Fatalf("expected INTEGER PRIMARY KEY id=1, got %#v", rows[0]["id"])
	}
	if rows[0].String("body") != bigText {
		t.Fatalf("overflow body mismatch: got len %d, want len %d", len(rows[0].String("body")), len(bigText))
	}
	if rows[179].String("title") != "thread-180" {
		t.Fatalf("unexpected last row title: %q", rows[179].String("title"))
	}
}

func TestMultiToolScanDedupAndIncrementalCache(t *testing.T) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		t.Skip("sqlite3 binary not available")
	}

	home := t.TempDir()
	now := time.Now().Truncate(time.Second)
	tsMs := now.UnixMilli()

	// 1. Antigravity transcript
	agPath := filepath.Join(home, ".gemini", "antigravity", "brain", "ag-conv-1", ".system_generated", "logs", "transcript.jsonl")
	writeFile(t, agPath, fmt.Sprintf(`{"type":"USER_INPUT","timestamp_ms":%d,"content":"Inspect auth flow"}
{"type":"PLANNER_RESPONSE","timestamp_ms":%d,"content":"Checking auth.go with sk-abcdefghijklmnop123456"}
`, tsMs, tsMs+1000))

	// 2. Claude Code JSONL
	claudePath := filepath.Join(home, ".claude", "projects", "demo", "claude-1.jsonl")
	writeFile(t, claudePath, fmt.Sprintf(`{"type":"user","cwd":"/repo/demo","gitBranch":"main","timestamp_ms":%d,"message":{"role":"user","content":"Add unit tests"}}
{"type":"assistant","timestamp_ms":%d,"message":{"role":"assistant","model":"claude-sonnet-4","content":[{"type":"text","text":"Added tests."},{"type":"tool_use","name":"Edit","input":{"file_path":"foo_test.go"}}]}}
`, tsMs, tsMs+2000))

	// 3. Codex JSONL (paired with T3 Code orchestrator below)
	codexPath := filepath.Join(home, ".codex", "sessions", "2026", "codex-1.jsonl")
	writeFile(t, codexPath, fmt.Sprintf(`{"type":"session_meta","timestamp_ms":%d,"payload":{"id":"codex-session-uuid-1234","cwd":"/Users/dev/PrismKit","git":{"branch":"feat/sync"},"model":"gpt-5.3-codex"}}
{"type":"response_item","timestamp_ms":%d,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Implement cross-platform node sync"}]}}
{"type":"response_item","timestamp_ms":%d,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Implemented node sync cleanly."}]}}
`, tsMs, tsMs+1000, tsMs+5000))

	// 4. T3 Code SQLite matching Codex by (normalized projectPath, first prompt hash, started_at diff <= 15s)
	t3Path := filepath.Join(home, ".t3", "userdata", "statev2.sqlite")
	if err := os.MkdirAll(filepath.Dir(t3Path), 0o755); err != nil {
		t.Fatal(err)
	}
	t3SQL := fmt.Sprintf(`
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, project_path TEXT, git_branch TEXT, created_at_ms INTEGER, updated_at_ms INTEGER);
CREATE TABLE messages (id INTEGER PRIMARY KEY, thread_id TEXT, role TEXT, content TEXT, created_at_ms INTEGER);
INSERT INTO threads VALUES ('t3-thread-99', 'T3: Node Sync Feature', '/Users/dev/PrismKit/', 'feat/sync', %d, %d);
INSERT INTO messages VALUES (1, 't3-thread-99', 'user', 'Implement cross-platform node sync', %d);
INSERT INTO messages VALUES (2, 't3-thread-99', 'assistant', 'Done.', %d);
`, tsMs+3000, tsMs+6000, tsMs+3000, tsMs+6000)
	cmd := exec.Command(sqliteBin, t3Path)
	cmd.Stdin = strings.NewReader(t3SQL)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("t3 sqlite setup failed: %v\n%s", err, string(out))
	}

	// 5. Gemini CLI JSON
	geminiPath := filepath.Join(home, ".gemini", "tmp", "proj1", "chats", "session-gem-1.json")
	writeFile(t, geminiPath, fmt.Sprintf(`{"sessionId":"gem-1","cwd":"/repo/gem","messages":[{"role":"user","timestamp_ms":%d,"content":"Hello Gemini"},{"role":"model","timestamp_ms":%d,"content":"Hi there"}]}`, tsMs, tsMs+500))

	// 6. Cursor state.vscdb
	cursorDB := filepath.Join(home, ".config", "Cursor", "User", "globalStorage", "state.vscdb")
	if err := os.MkdirAll(filepath.Dir(cursorDB), 0o755); err != nil {
		t.Fatal(err)
	}
	cursorVal := `{"allComposers":[{"composerId":"cur-1","name":"Cursor refactor","conversation":[{"role":"user","text":"Refactor parser"},{"role":"assistant","text":"Refactored"}]}]}`
	curSQL := fmt.Sprintf(`CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT); INSERT INTO ItemTable VALUES ('composer.composerData', '%s');`, cursorVal)
	curCmd := exec.Command(sqliteBin, cursorDB)
	curCmd.Stdin = strings.NewReader(curSQL)
	if out, err := curCmd.CombinedOutput(); err != nil {
		t.Fatalf("cursor sqlite setup failed: %v\n%s", err, string(out))
	}

	// 7. Aider markdown history
	aiderPath := filepath.Join(home, ".aider.chat.history.md")
	writeFile(t, aiderPath, "# aider chat started\n\n#### Add README badges\nAdded badges to README.md.\n")

	scanner := NewScanner(home)
	id := testIdentity()
	sessions := scanner.Scan(id)

	byTool := make(map[string]protocol.CanonicalSession)
	for _, s := range sessions {
		byTool[s.Tool] = s
	}

	// Verify expected tools present
	for _, tool := range []string{protocol.ToolAntigravity, protocol.ToolClaude, protocol.ToolCodex, protocol.ToolGemini, protocol.ToolCursor, protocol.ToolAider} {
		if _, ok := byTool[tool]; !ok {
			t.Errorf("expected tool %q to be scanned; got tools: %v", tool, keys(byTool))
		}
	}

	// Verify T3Code deduplicated into Codex
	if _, stillHasT3 := byTool[protocol.ToolT3Code]; stillHasT3 {
		t.Errorf("expected t3code session to be merged into codex")
	}
	codexSess := byTool[protocol.ToolCodex]
	if codexSess.ViaOrchestrator != protocol.ToolT3Code {
		t.Errorf("expected codex via_orchestrator=%q, got %q", protocol.ToolT3Code, codexSess.ViaOrchestrator)
	}
	if codexSess.Title != "T3: Node Sync Feature" {
		t.Errorf("expected orchestrator title preserved, got %q", codexSess.Title)
	}
	if len(codexSess.Turns) == 0 || !strings.Contains(codexSess.Turns[0].AssistantText, "Implemented node sync cleanly.") {
		t.Errorf("expected richer codex turns preserved, got %+v", codexSess.Turns)
	}

	// Verify Antigravity secret redacted
	agSess := byTool[protocol.ToolAntigravity]
	if len(agSess.Turns) == 0 || strings.Contains(agSess.Turns[0].AssistantText, "abcdefghijklmnop123456") {
		t.Errorf("expected Antigravity secret redacted, got %+v", agSess.Turns)
	}

	// Verify incremental cache hit on second scan
	sessions2 := scanner.Scan(id)
	if len(sessions2) != len(sessions) {
		t.Fatalf("second scan count mismatch: %d vs %d", len(sessions2), len(sessions))
	}
	if len(scanner.fileCache) == 0 {
		t.Fatalf("expected fileCache to be populated")
	}

	// Modify Claude file -> cache picks up updated content
	updated := fmt.Sprintf(`{"type":"user","cwd":"/repo/demo","gitBranch":"main","timestamp_ms":%d,"message":{"role":"user","content":"Add MORE unit tests"}}
{"type":"assistant","timestamp_ms":%d,"message":{"role":"assistant","model":"claude-sonnet-4","content":"Done more tests."}}
`, tsMs, tsMs+9000)
	writeFile(t, claudePath, updated)
	future := time.Now().Add(2 * time.Second)
	_ = os.Chtimes(claudePath, future, future)

	sessions3 := scanner.Scan(id)
	foundUpdated := false
	for _, s := range sessions3 {
		if s.Tool == protocol.ToolClaude && len(s.Turns) > 0 && strings.Contains(s.Turns[0].UserText, "MORE unit tests") {
			foundUpdated = true
		}
	}
	if !foundUpdated {
		t.Errorf("expected incremental scan to pick up updated Claude session")
	}
}

func TestDeduplicateByExplicitChildSessionID(t *testing.T) {
	id := "node1"
	worker := protocol.CanonicalSession{
		GlobalID:     id + ":claude:child-uuid-987654",
		RawSessionID: "child-uuid-987654",
		NodeID:       id,
		Tool:         protocol.ToolClaude,
		ProjectPath:  "/a",
		StartedAtMs:  1000,
		UpdatedAtMs:  5000,
		Turns:        []protocol.CanonicalTurn{{TurnIndex: 1, UserText: "alpha", AssistantText: "very detailed response here"}},
		TurnCount:    1,
	}
	orch := protocol.CanonicalSession{
		GlobalID:     id + ":alma:alma-wrap-1",
		RawSessionID: "alma-wrap-1",
		NodeID:       id,
		Tool:         protocol.ToolAlma,
		Title:        "Alma Wrapper Title",
		ProjectPath:  "/b",
		StartedAtMs:  900000,
		UpdatedAtMs:  905000,
		Turns:        []protocol.CanonicalTurn{{TurnIndex: 1, UserText: "beta", ToolSummary: []string{"child_session:child-uuid-987654"}}},
		TurnCount:    1,
	}
	deduped := DeduplicateOrchestrators([]protocol.CanonicalSession{orch, worker})
	if len(deduped) != 1 {
		t.Fatalf("expected 1 merged session, got %d", len(deduped))
	}
	if deduped[0].Tool != protocol.ToolClaude || deduped[0].ViaOrchestrator != protocol.ToolAlma {
		t.Fatalf("unexpected merged tool/orchestrator: %+v", deduped[0])
	}
	if deduped[0].Title != "Alma Wrapper Title" {
		t.Fatalf("expected Alma title preserved, got %q", deduped[0].Title)
	}
}

func TestUTF8SafeSanitizeAndRealWorldFormats(t *testing.T) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		t.Skip("sqlite3 binary not available")
	}

	// UTF-8 Chinese truncation must remain valid UTF-8
	bigCJK := strings.Repeat("中文测试字符", 1500)
	sanitized := SanitizeText(bigCJK, true)
	if !strings.Contains(sanitized, "[Tool output collapsed:") {
		t.Fatalf("expected CJK output to collapse")
	}
	if strings.ContainsRune(sanitized, '\uFFFD') {
		t.Fatalf("sanitized CJK contains invalid UTF-8 replacement char")
	}

	// New secret patterns
	sec := SanitizeText("bearer abcdefghijklmnopqrstuvwxyz123456\nAIzaSyA123456789012345678901234567890123\nglpat-1234567890abcdefghij\n-----BEGIN RSA PRIVATE KEY-----\nSECRET\n-----END RSA PRIVATE KEY-----", true)
	for _, want := range []string{"Bearer ***REDACTED***", "AIza***REDACTED***", "glpat-***REDACTED***", "[PRIVATE KEY ***REDACTED***]"} {
		if !strings.Contains(sec, want) {
			t.Errorf("expected %q in %q", want, sec)
		}
	}

	home := t.TempDir()

	// Antigravity: <USER_REQUEST>, Active Workspaces, created_at, JSON-quoted Path, ghost skipped
	agGood := filepath.Join(home, ".gemini", "antigravity", "brain", "ag-go-1", ".system_generated", "logs", "transcript.jsonl")
	writeFile(t, agGood, strings.Join([]string{
		`{"type":"USER_INPUT","source":"USER_EXPLICIT","created_at":"2026-12-28T08:00:00Z","content":"<USER_REQUEST>\n实现 Go 端解析修复\n</USER_REQUEST>\n<ADDITIONAL_METADATA>time</ADDITIONAL_METADATA>"}`,
		`{"type":"SYSTEM_MESSAGE","source":"SYSTEM_SDK","created_at":"2026-12-28T08:00:01Z","content":"Active Workspaces:\n- /Users/dev/PrismKit\n"}`,
		`{"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-28T08:00:05Z","content":"已完成","tool_calls":[{"name":"read_file","args":{"Path":"\"/Users/dev/PrismKit/main.go\""}}]}`,
	}, "\n"))
	agGhost := filepath.Join(home, ".gemini", "antigravity", "brain", "ag-ghost", ".system_generated", "logs", "transcript.jsonl")
	writeFile(t, agGhost, `{"type":"PLANNER_RESPONSE","source":"MODEL","created_at":"2026-12-28T08:00:05Z","tool_calls":[{"name":"read_file","args":{"Path":"\"/tmp/a\""}}]}`)

	// Codex boilerplate stripped
	cdx := filepath.Join(home, ".codex", "sessions", "2026", "r.jsonl")
	writeFile(t, cdx, strings.Join([]string{
		`{"type":"session_meta","timestamp_ms":1798444800000,"payload":{"id":"cdx-1","cwd":"/Users/dev/PrismKit"}}`,
		`{"type":"response_item","timestamp_ms":1798444801000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions"},{"type":"input_text","text":"<environment_context>ctx</environment_context>"}]}}`,
		`{"type":"response_item","timestamp_ms":1798444802000,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"真正的问题"}]}}`,
		`{"type":"response_item","timestamp_ms":1798444803000,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"真正的回答"}]}}`,
	}, "\n"))

	// Cursor cursorDiskKV format
	curDB := filepath.Join(home, ".config", "Cursor", "User", "globalStorage", "state.vscdb")
	if err := os.MkdirAll(filepath.Dir(curDB), 0o755); err != nil {
		t.Fatal(err)
	}
	curSQL := `CREATE TABLE cursorDiskKV (key TEXT PRIMARY KEY, value TEXT);
INSERT INTO cursorDiskKV VALUES ('composerData:ckv1', '{"name":"KV Chat","createdAt":1798444800000,"fullConversationHeadersOnly":[{"bubbleId":"b1"},{"bubbleId":"b2"}]}');
INSERT INTO cursorDiskKV VALUES ('bubbleId:ckv1:b1', '{"type":1,"text":"KV user"}');
INSERT INTO cursorDiskKV VALUES ('bubbleId:ckv1:b2', '{"type":2,"text":"KV assistant"}');`
	cmd := exec.Command(sqliteBin, curDB)
	cmd.Stdin = strings.NewReader(curSQL)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("cursor kv setup failed: %v %s", err, string(out))
	}

	scanner := NewScanner(home)
	sessions := scanner.Scan(testIdentity())
	var agCount int
	var gotAG, gotCodex, gotCursor *protocol.CanonicalSession
	for i := range sessions {
		s := &sessions[i]
		switch s.Tool {
		case protocol.ToolAntigravity:
			agCount++
			gotAG = s
		case protocol.ToolCodex:
			gotCodex = s
		case protocol.ToolCursor:
			gotCursor = s
		}
	}
	if agCount != 1 || gotAG == nil || gotAG.Title != "实现 Go 端解析修复" || gotAG.ProjectName != "PrismKit" {
		t.Fatalf("unexpected AG result: count=%d sess=%+v", agCount, gotAG)
	}
	if len(gotAG.TouchedFiles) != 1 || gotAG.TouchedFiles[0] != "/Users/dev/PrismKit/main.go" {
		t.Fatalf("unexpected AG touched files: %v", gotAG.TouchedFiles)
	}
	if gotCodex == nil || gotCodex.Title != "真正的问题" {
		t.Fatalf("unexpected Codex title: %+v", gotCodex)
	}
	if gotCursor == nil || gotCursor.Title != "KV Chat" || len(gotCursor.Turns) != 1 {
		t.Fatalf("unexpected Cursor KV result: %+v", gotCursor)
	}
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func keys[V any](m map[string]V) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

func TestScanSummariesAndLoadSessionDetail(t *testing.T) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		t.Skip("sqlite3 binary not available")
	}

	home := t.TempDir()
	tsMs := time.Now().Truncate(time.Second).UnixMilli()

	// Codex worker paired with T3 Code orchestrator
	tsISO := func(ms int64) string { return time.UnixMilli(ms).UTC().Format(time.RFC3339) }
	codexPath := filepath.Join(home, ".codex", "sessions", "2026", "codex-sum.jsonl")
	writeFile(t, codexPath, strings.Join([]string{
		fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"cdx-sum-1","cwd":"/repo/app","model":"gpt-5.3-codex"}}`, tsISO(tsMs)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Optimize scanner memory"}]}}`, tsISO(tsMs+1000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"reasoning","summary":[],"encrypted_content":"huge-blob"}}`, tsISO(tsMs+2000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"massive output"}}`, tsISO(tsMs+3000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":{}}}`, tsISO(tsMs+4000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done optimizing memory!"}]}}`, tsISO(tsMs+5000)),
	}, "\n")+"\n")

	t3Path := filepath.Join(home, ".t3", "userdata", "statev2.sqlite")
	if err := os.MkdirAll(filepath.Dir(t3Path), 0o755); err != nil {
		t.Fatal(err)
	}
	t3SQL := fmt.Sprintf(`
PRAGMA journal_mode = WAL;
CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, project_path TEXT, created_at_ms INTEGER, updated_at_ms INTEGER);
CREATE TABLE messages (id INTEGER PRIMARY KEY, thread_id TEXT, role TEXT, content TEXT, created_at_ms INTEGER);
INSERT INTO threads VALUES ('t3-sum-1', 'T3: Memory Optimization', '/repo/app', %d, %d);
INSERT INTO messages VALUES (1, 't3-sum-1', 'user', 'Optimize scanner memory', %d);
INSERT INTO messages VALUES (2, 't3-sum-1', 'assistant', 'Done.', %d);
`, tsMs, tsMs+5000, tsMs, tsMs+5000)
	cmd := exec.Command(sqliteBin, t3Path)
	cmd.Stdin = strings.NewReader(t3SQL)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("t3 sqlite setup failed: %v\n%s", err, string(out))
	}

	// Standalone Antigravity session
	agPath := filepath.Join(home, ".gemini", "antigravity", "brain", "ag-sum-1", ".system_generated", "logs", "transcript.jsonl")
	writeFile(t, agPath, strings.Join([]string{
		`{"type":"GENERIC","created_at":"2026-12-28T08:00:00Z","content":"noise"}`,
		`{"type":"SYSTEM_MESSAGE","created_at":"2026-12-28T08:00:01Z","content":"Active Workspaces:\n- /repo/ag\n"}`,
		`{"type":"USER_INPUT","created_at":"2026-12-28T08:00:02Z","content":"<USER_REQUEST>\nHello summary\n</USER_REQUEST>"}`,
		`{"type":"PLANNER_RESPONSE","created_at":"2026-12-28T08:00:03Z","content":"Hi summary!"}`,
	}, "\n")+"\n")

	scanner := NewScanner(home)
	id := testIdentity()
	summaries := scanner.ScanSummaries(id)
	if len(summaries) != 2 {
		t.Fatalf("expected 2 summaries (codex+t3 merged, ag standalone), got %d: %+v", len(summaries), summaries)
	}
	var codexSum, agSum *protocol.CanonicalSession
	for i := range summaries {
		if summaries[i].Turns != nil {
			t.Fatalf("expected summary Turns to be nil, got len=%d for %s", len(summaries[i].Turns), summaries[i].GlobalID)
		}
		if summaries[i].TurnCount != 1 {
			t.Fatalf("expected TurnCount=1 for %s, got %d", summaries[i].GlobalID, summaries[i].TurnCount)
		}
		switch summaries[i].Tool {
		case protocol.ToolCodex:
			codexSum = &summaries[i]
		case protocol.ToolAntigravity:
			agSum = &summaries[i]
		}
	}
	if codexSum == nil || agSum == nil {
		t.Fatalf("missing expected summaries: codex=%v ag=%v", codexSum, agSum)
	}
	if codexSum.Title != "T3: Memory Optimization" || codexSum.ViaOrchestrator != protocol.ToolT3Code {
		t.Fatalf("unexpected codex summary merge: %+v", codexSum)
	}

	// Ensure fileCache stores zero full Turns.
	for path, entry := range scanner.fileCache {
		for _, cs := range entry.sessions {
			if cs.summary.Turns != nil {
				t.Fatalf("fileCache retained full Turns for %s", path)
			}
		}
	}

	// LoadSessionDetail on merged Codex+T3 session re-parses only its backing files and applies dedup merge.
	detail, ok := scanner.LoadSessionDetail(id, codexSum.GlobalID)
	if !ok || detail == nil {
		t.Fatalf("LoadSessionDetail failed for %s", codexSum.GlobalID)
	}
	if detail.Title != "T3: Memory Optimization" || detail.ViaOrchestrator != protocol.ToolT3Code {
		t.Fatalf("expected merged detail metadata, got %+v", detail)
	}
	if len(detail.Turns) != 1 || !strings.Contains(detail.Turns[0].AssistantText, "Done optimizing memory!") {
		t.Fatalf("unexpected codex detail turns: %+v", detail.Turns)
	}

	// LoadSessionDetail on standalone Antigravity session.
	agDetail, ok := scanner.LoadSessionDetail(id, agSum.RawSessionID)
	if !ok || agDetail == nil || len(agDetail.Turns) != 1 || agDetail.Turns[0].AssistantText != "Hi summary!" {
		t.Fatalf("unexpected ag detail: ok=%v detail=%+v", ok, agDetail)
	}

	// WAL update invalidates SQLite cache entry.
	upd := fmt.Sprintf(`INSERT INTO threads VALUES ('t3-sum-2', 'T3: Brand New Thread', '/repo/other', %d, %d);
INSERT INTO messages VALUES (3, 't3-sum-2', 'user', 'Second thread', %d);
INSERT INTO messages VALUES (4, 't3-sum-2', 'assistant', 'Second reply', %d);`, tsMs+9000, tsMs+10000, tsMs+9000, tsMs+10000)
	cmd2 := exec.Command(sqliteBin, t3Path)
	cmd2.Stdin = strings.NewReader(upd)
	if out, err := cmd2.CombinedOutput(); err != nil {
		t.Fatalf("t3 wal update failed: %v\n%s", err, string(out))
	}
	summaries2 := scanner.ScanSummaries(id)
	if len(summaries2) != 3 {
		t.Fatalf("expected WAL update to invalidate cache and yield 3 summaries, got %d", len(summaries2))
	}
}

func TestFastSkipJSONLLineParity(t *testing.T) {
	codexSkips := []string{
		`{"timestamp":"2026-12-28T08:00:01Z","type":"response_item","payload":{"type":"function_call_output","call_id":"1","output":"big"}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"2","output":"big"}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"response_item","payload":{"type":"reasoning","encrypted_content":"abc"}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"response_item","payload":{"type":"ghost_snapshot","data":{}}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"event_msg","payload":{"type":"token_count","info":{}}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"event_msg","payload":{"type":"agent_reasoning","text":"hmm"}}`,
	}
	for _, line := range codexSkips {
		if !fastSkipJSONLLine([]byte(line), protocol.ToolCodex, false, true) {
			t.Errorf("expected codex line to be skipped: %s", line)
		}
		if ts := fastExtractTimestampMs([]byte(line)); ts == 0 {
			t.Errorf("expected fastExtractTimestampMs to extract timestamp from: %s", line)
		}
	}

	codexKeeps := []string{
		`{"timestamp":"2026-12-28T08:00:00Z","type":"session_meta","payload":{"id":"s1","cwd":"/a"}}`,
		`{"timestamp":"2026-12-28T08:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":"function_call_output mentioned"}}`,
		`{"timestamp":"2026-12-28T08:00:02Z","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{}"}}`,
		`{"timestamp":"2026-12-28T08:00:03Z","type":"response_item","payload":{"type":"custom_tool_call","name":"patch","arguments":"{}"}}`,
		`{"timestamp":"2026-12-28T08:00:04Z","type":"event_msg","payload":{"type":"user_message","message":"hi"}}`,
	}
	for _, line := range codexKeeps {
		if fastSkipJSONLLine([]byte(line), protocol.ToolCodex, false, true) {
			t.Errorf("expected codex line to be KEPT: %s", line)
		}
	}

	if !fastSkipJSONLLine([]byte(`{"type":"GENERIC","content":"x"}`), protocol.ToolAntigravity, false, false) {
		t.Errorf("expected AG GENERIC to be skipped")
	}
	if !fastSkipJSONLLine([]byte(`{"type":"SYSTEM_MESSAGE","content":"no workspace here"}`), protocol.ToolAntigravity, false, false) {
		t.Errorf("expected AG SYSTEM_MESSAGE without Active Workspaces to be skipped")
	}
	if fastSkipJSONLLine([]byte(`{"type":"SYSTEM_MESSAGE","content":"Active Workspaces:\n- /repo"}`), protocol.ToolAntigravity, false, false) {
		t.Errorf("expected AG SYSTEM_MESSAGE with Active Workspaces to be KEPT when project path empty")
	}
	if fastSkipJSONLLine([]byte(`{"type":"USER_INPUT","content":"hi"}`), protocol.ToolAntigravity, false, false) {
		t.Errorf("expected AG USER_INPUT to be KEPT")
	}
}

func setupSQLiteDB(t *testing.T, dbPath string, stmts ...string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(dbPath), 0o755); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open sqlite %s: %v", dbPath, err)
	}
	defer db.Close()
	for _, stmt := range stmts {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatalf("exec sqlite stmt failed: %v\nSQL: %s", err, stmt)
		}
	}
}

func TestLoadSessionDetailsParsesSharedSQLiteOnce(t *testing.T) {
	home := t.TempDir()
	tsMs := time.Now().Truncate(time.Second).UnixMilli()
	tsISO := func(ms int64) string { return time.UnixMilli(ms).UTC().Format(time.RFC3339) }

	// 2 Codex worker sessions that will merge with T3 orchestrator threads.
	for i := 1; i <= 2; i++ {
		prompt := fmt.Sprintf("Merged worker prompt %d", i)
		proj := fmt.Sprintf("/repo/merged-%d", i)
		codexPath := filepath.Join(home, ".codex", "sessions", "2026", fmt.Sprintf("merged-%d.jsonl", i))
		writeFile(t, codexPath, strings.Join([]string{
			fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"cdx-m-%d","cwd":"%s","model":"gpt-5.3-codex"}}`, tsISO(tsMs+int64(i*10000)), i, proj),
			fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"%s"}]}}`, tsISO(tsMs+int64(i*10000)+500), prompt),
			fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Codex reply %d"}]}}`, tsISO(tsMs+int64(i*10000)+2000), i),
		}, "\n")+"\n")
	}

	// Single shared T3 SQLite DB containing 3 standalone + 2 matching orchestrator threads.
	t3Path := filepath.Join(home, ".t3", "userdata", "statev2.sqlite")
	setupSQLiteDB(t, t3Path,
		`CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT, project_path TEXT, created_at_ms INTEGER, updated_at_ms INTEGER);`,
		`CREATE TABLE messages (id INTEGER PRIMARY KEY, thread_id TEXT, role TEXT, content TEXT, created_at_ms INTEGER);`,
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-m-1', 'T3 Merged 1', '/repo/merged-1', %d, %d);`, tsMs+10000, tsMs+13000),
		fmt.Sprintf(`INSERT INTO messages VALUES (1, 't3-m-1', 'user', 'Merged worker prompt 1', %d);`, tsMs+10000),
		fmt.Sprintf(`INSERT INTO messages VALUES (2, 't3-m-1', 'assistant', 'T3 short 1', %d);`, tsMs+13000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-m-2', 'T3 Merged 2', '/repo/merged-2', %d, %d);`, tsMs+20000, tsMs+23000),
		fmt.Sprintf(`INSERT INTO messages VALUES (3, 't3-m-2', 'user', 'Merged worker prompt 2', %d);`, tsMs+20000),
		fmt.Sprintf(`INSERT INTO messages VALUES (4, 't3-m-2', 'assistant', 'T3 short 2', %d);`, tsMs+23000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-s-1', 'T3 Standalone 1', '/repo/s1', %d, %d);`, tsMs+30000, tsMs+31000),
		fmt.Sprintf(`INSERT INTO messages VALUES (5, 't3-s-1', 'user', 'Standalone Q1', %d);`, tsMs+30000),
		fmt.Sprintf(`INSERT INTO messages VALUES (6, 't3-s-1', 'assistant', 'Standalone A1', %d);`, tsMs+31000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-s-2', 'T3 Standalone 2', '/repo/s2', %d, %d);`, tsMs+40000, tsMs+41000),
		fmt.Sprintf(`INSERT INTO messages VALUES (7, 't3-s-2', 'user', 'Standalone Q2', %d);`, tsMs+40000),
		fmt.Sprintf(`INSERT INTO messages VALUES (8, 't3-s-2', 'assistant', 'Standalone A2', %d);`, tsMs+41000),
		fmt.Sprintf(`INSERT INTO threads VALUES ('t3-s-3', 'T3 Standalone 3', '/repo/s3', %d, %d);`, tsMs+50000, tsMs+51000),
		fmt.Sprintf(`INSERT INTO messages VALUES (9, 't3-s-3', 'user', 'Standalone Q3', %d);`, tsMs+50000),
		fmt.Sprintf(`INSERT INTO messages VALUES (10, 't3-s-3', 'assistant', 'Standalone A3', %d);`, tsMs+51000),
	)

	scanner := NewScanner(home)
	id := testIdentity()
	summaries := scanner.ScanSummaries(id)
	if len(summaries) != 5 {
		t.Fatalf("expected 5 summaries (2 merged codex + 3 standalone t3code), got %d: %+v", len(summaries), summaries)
	}

	var countMu sync.Mutex
	parseCounts := make(map[string]int)
	scanner.onParseFile = func(path string) {
		countMu.Lock()
		parseCounts[filepath.Clean(path)]++
		countMu.Unlock()
	}

	reqIDs := make([]string, 0, len(summaries))
	for _, s := range summaries {
		reqIDs = append(reqIDs, s.GlobalID)
	}
	// Include a duplicate request ID to ensure request deduplication works too.
	reqIDs = append(reqIDs, reqIDs[0])

	details := scanner.LoadSessionDetails(id, reqIDs)
	if len(details) != 5 {
		t.Fatalf("expected 5 loaded details, got %d", len(details))
	}
	if got := parseCounts[filepath.Clean(t3Path)]; got != 1 {
		t.Fatalf("expected shared SQLite DB %s to be parsed exactly 1 time, got %d (all counts: %v)", t3Path, got, parseCounts)
	}

	var mergedCount, standaloneCount int
	for _, s := range summaries {
		det, ok := details[s.GlobalID]
		if !ok || det == nil {
			t.Fatalf("missing detail for %s", s.GlobalID)
		}
		if len(det.Turns) == 0 {
			t.Fatalf("expected non-empty turns for %s", s.GlobalID)
		}
		switch det.Tool {
		case protocol.ToolCodex:
			if det.ViaOrchestrator != protocol.ToolT3Code {
				t.Fatalf("expected merged codex via_orchestrator=t3code, got %+v", det)
			}
			mergedCount++
		case protocol.ToolT3Code:
			standaloneCount++
		}
	}
	if mergedCount != 2 || standaloneCount != 3 {
		t.Fatalf("unexpected tool breakdown: merged=%d standalone=%d", mergedCount, standaloneCount)
	}
}

func TestDuplicateGlobalIDDeterministicResolution(t *testing.T) {
	home := t.TempDir()
	baseMs := int64(1798444800000)
	tsISO := func(ms int64) string { return time.UnixMilli(ms).UTC().Format(time.RFC3339) }

	// 3 Codex rollout files sharing session_meta.id = "dup-uuid-1":
	// 1. Older (should lose)
	writeFile(t, filepath.Join(home, ".codex", "sessions", "2026", "a-older.jsonl"), strings.Join([]string{
		fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"dup-uuid-1","cwd":"/repo/dup"}}`, tsISO(baseMs)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"old prompt"}]}}`, tsISO(baseMs+1000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"old answer"}]}}`, tsISO(baseMs+2000)),
	}, "\n")+"\n")

	// 2. Newer timestamp, 1 turn (should lose tie-break on TurnCount)
	writeFile(t, filepath.Join(home, ".codex", "sessions", "2026", "b-newer-fewer.jsonl"), strings.Join([]string{
		fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"dup-uuid-1","cwd":"/repo/dup"}}`, tsISO(baseMs)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"fewer turns"}]}}`, tsISO(baseMs+1000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"done"}]}}`, tsISO(baseMs+10000)),
	}, "\n")+"\n")

	// 3. Same newest timestamp, 2 turns (should WIN deterministically)
	writeFile(t, filepath.Join(home, ".codex", "archived_sessions", "c-newer-richer.jsonl"), strings.Join([]string{
		fmt.Sprintf(`{"timestamp":"%s","type":"session_meta","payload":{"id":"dup-uuid-1","cwd":"/repo/dup"}}`, tsISO(baseMs)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"richer winner"}]}}`, tsISO(baseMs+1000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"turn 1"}]}}`, tsISO(baseMs+3000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"follow up"}]}}`, tsISO(baseMs+5000)),
		fmt.Sprintf(`{"timestamp":"%s","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"turn 2"}]}}`, tsISO(baseMs+10000)),
	}, "\n")+"\n")

	id := testIdentity()
	scanner := NewScanner(home)

	summaries := scanner.ScanSummaries(id)
	if len(summaries) != 1 {
		t.Fatalf("ScanSummaries expected 1 deduped session, got %d: %+v", len(summaries), summaries)
	}
	if summaries[0].Title != "richer winner" || summaries[0].TurnCount != 2 {
		t.Fatalf("ScanSummaries picked wrong winner: %+v", summaries[0])
	}

	full := scanner.Scan(id)
	if len(full) != 1 {
		t.Fatalf("Scan expected 1 deduped session, got %d: %+v", len(full), full)
	}
	if full[0].Title != "richer winner" || full[0].TurnCount != 2 || len(full[0].Turns) != 2 {
		t.Fatalf("Scan picked wrong winner: %+v", full[0])
	}

	// Verify LoadSessionDetail resolves to the winning file as well.
	det, ok := scanner.LoadSessionDetail(id, full[0].GlobalID)
	if !ok || det == nil || det.Title != "richer winner" || len(det.Turns) != 2 {
		t.Fatalf("LoadSessionDetail picked wrong session: ok=%v det=%+v", ok, det)
	}
}

func TestProjectNameFromPath(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{`d:\Projects\yudao-cloud`, "yudao-cloud"},
		{`C:\Users\L\repo\\`, "repo"},
		{`/Users/ive4/Projects/PrismKit/`, "PrismKit"},
		{`/`, ""},
		{`\`, ""},
		{`   `, ""},
		{`standalone`, "standalone"},
	}
	for _, tc := range cases {
		if got := projectNameFromPath(tc.in); got != tc.want {
			t.Fatalf("projectNameFromPath(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
