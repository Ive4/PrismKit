// SPDX-License-Identifier: MIT
package adapters

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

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
