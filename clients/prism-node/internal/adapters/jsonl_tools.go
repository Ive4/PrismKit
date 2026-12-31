// SPDX-License-Identifier: MIT
package adapters

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

var (
	reAGUserReq   = regexp.MustCompile(`(?is)<USER_REQUEST>(.*?)</USER_REQUEST>`)
	reAGMeta      = regexp.MustCompile(`(?is)<ADDITIONAL_METADATA>.*?</ADDITIONAL_METADATA>`)
	reAGSettings  = regexp.MustCompile(`(?is)<USER_SETTINGS_CHANGE>.*?</USER_SETTINGS_CHANGE>`)
	codexBloatPre = []string{
		"# agents.md instructions",
		"<environment_context>",
		"<instructions>",
		"<permissions instructions>",
		"<openbot_saved_memories>",
		"<openbot_section_teammates>",
		"<collaboration_mode>",
	}
)

func parseJSONLFile(path, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) (*protocol.CanonicalSession, error) {
	sess, _, err := parseJSONLFileWithOffset(path, tool, id, info, redactSecrets)
	return sess, err
}

func isTailAppendTool(tool string) bool {
	switch tool {
	case protocol.ToolAntigravity, protocol.ToolClaude, protocol.ToolCodex, protocol.ToolPi:
		return true
	default:
		return false
	}
}

type jsonlParseState struct {
	path               string
	tool               string
	id                 *protocol.NodeIdentity
	defaultRawID       string
	redactSecrets      bool
	strictJSON         bool
	sess               *protocol.CanonicalSession
	modelSet           map[string]bool
	fileSet            map[string]bool
	currentTurn        *protocol.CanonicalTurn
	sawResponseItemMsg bool
}

func newJSONLParseState(path, tool string, id *protocol.NodeIdentity, rawID string, redactSecrets, strictJSON bool) *jsonlParseState {
	return &jsonlParseState{
		path:          path,
		tool:          tool,
		id:            id,
		defaultRawID:  rawID,
		redactSecrets: redactSecrets,
		strictJSON:    strictJSON,
		sess: &protocol.CanonicalSession{
			GlobalID:     id.NodeID + ":" + tool + ":" + rawID,
			RawSessionID: rawID,
			NodeID:       id.NodeID,
			NodeName:     id.NodeName,
			Platform:     id.Platform,
			Tool:         tool,
			Models:       []string{},
			TouchedFiles: []string{},
			Turns:        []protocol.CanonicalTurn{},
		},
		modelSet: make(map[string]bool),
		fileSet:  make(map[string]bool),
	}
}

func (st *jsonlParseState) flushTurn() {
	if st.currentTurn == nil {
		return
	}
	if st.currentTurn.UserText != "" || st.currentTurn.AssistantText != "" || len(st.currentTurn.ToolSummary) > 0 {
		st.currentTurn.UserText = SanitizeText(st.currentTurn.UserText, st.redactSecrets)
		st.currentTurn.AssistantText = SanitizeText(st.currentTurn.AssistantText, st.redactSecrets)
		if len(st.currentTurn.ToolSummary) > 40 {
			extra := len(st.currentTurn.ToolSummary) - 40
			st.currentTurn.ToolSummary = append(st.currentTurn.ToolSummary[:40], fmt.Sprintf("... (+%d more)", extra))
		}
		st.currentTurn.TurnIndex = len(st.sess.Turns) + 1
		st.sess.Turns = append(st.sess.Turns, *st.currentTurn)
	}
	st.currentTurn = nil
}

func (st *jsonlParseState) processLine(rawLine []byte) error {
	line := bytes.TrimSpace(rawLine)
	if len(line) == 0 {
		return nil
	}
	if line[0] != '{' {
		if st.strictJSON {
			return fmt.Errorf("non-json line in tail")
		}
		return nil
	}
	if fastSkipJSONLLine(line, st.tool, st.sawResponseItemMsg, st.sess.ProjectPath != "") {
		if ts := fastExtractTimestampMs(line); ts > 0 {
			updateSessionBounds(st.sess, ts)
		}
		return nil
	}
	var obj map[string]any
	if err := json.Unmarshal(line, &obj); err != nil {
		if st.strictJSON {
			return err
		}
		return nil
	}

	ts := extractTimestampMs(obj)
	updateSessionBounds(st.sess, ts)

	// Extract metadata fields commonly emitted across CLI agents.
	if sid := firstString(obj, "session_id", "sessionId", "conversation_id", "conversationId"); sid != "" && st.sess.RawSessionID == st.defaultRawID {
		st.sess.RawSessionID = sid
		st.sess.GlobalID = st.id.NodeID + ":" + st.tool + ":" + sid
	}
	if cwd := extractProjectPath(obj); cwd != "" && st.sess.ProjectPath == "" {
		st.sess.ProjectPath = cwd
		st.sess.ProjectName = projectNameFromPath(cwd)
	}
	if branch := firstString(obj, "gitBranch", "git_branch", "branch"); branch != "" && st.sess.GitBranch == "" {
		st.sess.GitBranch = branch
	}
	if title := firstString(obj, "title", "summary", "name"); title != "" && st.sess.Title == "" && len(title) < 200 {
		st.sess.Title = strings.TrimSpace(title)
	}
	if m := extractModel(obj); m != "" && !st.modelSet[m] {
		st.modelSet[m] = true
		st.sess.Models = append(st.sess.Models, m)
	}

	upperType := strings.ToUpper(firstString(obj, "type"))
	upperSource := strings.ToUpper(firstString(obj, "source"))
	if st.tool == protocol.ToolAntigravity {
		if upperType == "SYSTEM_MESSAGE" || upperSource == "SYSTEM" || upperSource == "SYSTEM_SDK" {
			if st.sess.ProjectPath == "" {
				if ws := extractAGWorkspacePath(firstString(obj, "content")); ws != "" {
					st.sess.ProjectPath = ws
					st.sess.ProjectName = projectNameFromPath(ws)
				}
			}
			return nil
		}
		if upperType == "GENERIC" {
			return nil
		}
	}

	outerType := strings.ToLower(firstString(obj, "type"))
	// Tool-specific payload envelope handling.
	if payload, ok := obj["payload"].(map[string]any); ok {
		if outerType == "session_meta" {
			if sid := firstString(payload, "id", "session_id"); sid != "" {
				st.sess.RawSessionID = sid
				st.sess.GlobalID = st.id.NodeID + ":" + st.tool + ":" + sid
			}
			if cwd := firstString(payload, "cwd", "project_path"); cwd != "" {
				st.sess.ProjectPath = cwd
				st.sess.ProjectName = projectNameFromPath(cwd)
			}
			if gitObj, ok := payload["git"].(map[string]any); ok {
				if br := firstString(gitObj, "branch"); br != "" {
					st.sess.GitBranch = br
				}
			}
			if m := firstString(payload, "model"); m != "" && !st.modelSet[m] {
				st.modelSet[m] = true
				st.sess.Models = append(st.sess.Models, m)
			}
			return nil
		}
		pType := strings.ToLower(firstString(payload, "type"))
		if outerType == "event_msg" && (pType == "user_message" || pType == "agent_message") && st.sawResponseItemMsg {
			return nil
		}
		if pType == "message" || firstString(payload, "role") != "" {
			if outerType == "response_item" {
				st.sawResponseItemMsg = true
			}
			obj = payload
		} else if pType == "function_call" || pType == "custom_tool_call" {
			name := firstString(payload, "name", "tool")
			if name != "" {
				if st.currentTurn == nil {
					st.currentTurn = &protocol.CanonicalTurn{TimestampMs: ts}
				}
				summary := summarizeToolCall(name, payload["arguments"], st.fileSet)
				if summary != "" {
					st.currentTurn.ToolSummary = append(st.currentTurn.ToolSummary, summary)
				}
			}
			return nil
		}
	}

	role := extractRole(obj)
	text := extractMessageText(obj)
	if st.tool == protocol.ToolCodex {
		text = stripCodexBoilerplateFromObj(obj)
	}
	tools := extractToolSummaries(obj, st.fileSet)

	// Antigravity transcript records: {"type":"USER_INPUT",...} / {"type":"PLANNER_RESPONSE",...}
	if role == "" {
		switch strings.ToUpper(firstString(obj, "type")) {
		case "USER_INPUT", "USER", "HUMAN":
			role = "user"
		case "PLANNER_RESPONSE", "ASSISTANT", "MODEL":
			role = "assistant"
		case "TOOL_CALL", "TOOL_USE":
			if st.currentTurn == nil {
				st.currentTurn = &protocol.CanonicalTurn{TimestampMs: ts}
			}
			if name := firstString(obj, "name", "tool_name", "tool"); name != "" {
				st.currentTurn.ToolSummary = append(st.currentTurn.ToolSummary, summarizeToolCall(name, firstNonNil(obj["input"], obj["args"], obj["arguments"]), st.fileSet))
			}
			return nil
		}
	}
	if st.tool == protocol.ToolAntigravity && role == "user" {
		text = cleanAntigravityUserInput(text)
	}

	if role == "user" {
		if text == "" {
			return nil
		}
		if st.currentTurn != nil && (st.currentTurn.UserText != "" || st.currentTurn.AssistantText != "") {
			st.flushTurn()
		}
		if st.currentTurn == nil {
			st.currentTurn = &protocol.CanonicalTurn{TimestampMs: ts}
		}
		if st.currentTurn.UserText != "" {
			st.currentTurn.UserText += "\n"
		}
		st.currentTurn.UserText += text
		if st.currentTurn.TimestampMs == 0 {
			st.currentTurn.TimestampMs = ts
		}
	} else if role == "assistant" {
		if st.currentTurn == nil {
			st.currentTurn = &protocol.CanonicalTurn{TimestampMs: ts}
		}
		if text != "" {
			if st.currentTurn.AssistantText != "" {
				st.currentTurn.AssistantText += "\n"
			}
			st.currentTurn.AssistantText += text
		}
		if len(tools) > 0 {
			st.currentTurn.ToolSummary = append(st.currentTurn.ToolSummary, tools...)
		}
	} else if len(tools) > 0 {
		if st.currentTurn == nil {
			st.currentTurn = &protocol.CanonicalTurn{TimestampMs: ts}
		}
		st.currentTurn.ToolSummary = append(st.currentTurn.ToolSummary, tools...)
	}
	return nil
}

func parseJSONLFileWithOffset(path, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) (*protocol.CanonicalSession, int64, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, 0, err
	}
	defer f.Close()

	rawID := deriveRawSessionID(path, tool)
	st := newJSONLParseState(path, tool, id, rawID, redactSecrets, false)

	reader := bufio.NewReaderSize(f, 64*1024)
	var byteOffset int64
	var lastCompleteOffset int64
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > 0 {
			byteOffset += int64(len(line))
			endsWithNL := line[len(line)-1] == '\n'
			if endsWithNL {
				lastCompleteOffset = byteOffset
				_ = st.processLine(line)
			} else if isTailAppendTool(tool) && !json.Valid(bytes.TrimSpace(line)) {
				// Genuine partial trailing line: leave lastCompleteOffset before it
				// so the next incremental read picks it up cleanly once completed.
			} else {
				_ = st.processLine(line)
				lastCompleteOffset = byteOffset
			}
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, 0, err
		}
	}
	st.flushTurn()

	sess := st.sess
	for fpath := range st.fileSet {
		sess.TouchedFiles = append(sess.TouchedFiles, fpath)
	}
	if tool == protocol.ToolAntigravity {
		hasText := false
		for _, t := range sess.Turns {
			if strings.TrimSpace(t.UserText) != "" || strings.TrimSpace(t.AssistantText) != "" {
				hasText = true
				break
			}
		}
		if !hasText {
			return nil, lastCompleteOffset, nil
		}
	}
	if len(sess.Turns) == 0 && sess.Title == "" {
		return nil, lastCompleteOffset, nil
	}
	if sess.Title == "" {
		sess.Title = deriveTitleFromTurns(sess.Turns, sess.RawSessionID)
	}
	mtimeMs := info.ModTime().UnixMilli()
	if sess.StartedAtMs == 0 {
		sess.StartedAtMs = mtimeMs
	}
	if sess.UpdatedAtMs == 0 {
		sess.UpdatedAtMs = mtimeMs
	}
	sess.TurnCount = len(sess.Turns)
	sess.NormalizeSlices()
	return sess, lastCompleteOffset, nil
}

// tailParseJSONLFile reads only newly appended complete newline-terminated lines
// starting at cur.LastOffset for supported JSONL tools.
// Returns (append, newOffset, true) when tail-append succeeded (append may be nil if
// only a partial trailing line or skipped event lines were present).
// Returns (nil, 0, false) when the caller must fall back to a full file parse.
func tailParseJSONLFile(
	path, tool string,
	id *protocol.NodeIdentity,
	info os.FileInfo,
	cur store.ScanCursor,
	currentInode uint64,
	stStore *store.Store,
	redactSecrets bool,
) (*TailAppend, int64, bool) {
	if !isTailAppendTool(tool) || stStore == nil {
		return nil, 0, false
	}
	if cur.LastOffset <= 0 || info.Size() <= cur.LastOffset {
		return nil, 0, false
	}
	if cur.FileInode == 0 || currentInode == 0 || cur.FileInode != currentInode {
		return nil, 0, false
	}

	f, err := os.Open(path)
	if err != nil {
		return nil, 0, false
	}
	defer f.Close()

	rawID := deriveRawSessionID(path, tool)
	globalID := id.NodeID + ":" + tool + ":" + rawID
	summary, found, err := stStore.GetSessionSummary(globalID)
	if (err != nil || !found || summary == nil) && tool == protocol.ToolCodex {
		// Codex sessions commonly override the filename-derived ID with session_meta.payload.id on line 1.
		headBuf := make([]byte, 64*1024)
		n, _ := io.ReadFull(io.LimitReader(f, cur.LastOffset), headBuf)
		if n > 0 {
			headLine := headBuf[:n]
			if nl := bytes.IndexByte(headLine, '\n'); nl >= 0 {
				headLine = headLine[:nl]
			}
			psHead := newJSONLParseState(path, tool, id, rawID, redactSecrets, false)
			if psHead.processLine(headLine) == nil && psHead.sess.RawSessionID != "" && psHead.sess.RawSessionID != rawID {
				rawID = psHead.sess.RawSessionID
				globalID = id.NodeID + ":" + tool + ":" + rawID
				summary, found, err = stStore.GetSessionSummary(globalID)
			}
		}
	}
	if err != nil || !found || summary == nil {
		return nil, 0, false
	}

	if _, err := f.Seek(cur.LastOffset, io.SeekStart); err != nil {
		return nil, 0, false
	}
	buf, err := io.ReadAll(io.LimitReader(f, 32<<20))
	if err != nil {
		return nil, 0, false
	}
	lastNL := bytes.LastIndexByte(buf, '\n')
	if lastNL < 0 {
		// Only a partial trailing line exists so far; keep existing offset.
		return nil, cur.LastOffset, true
	}

	complete := buf[:lastNL+1]
	newOffset := cur.LastOffset + int64(lastNL+1)

	ps := newJSONLParseState(path, tool, id, rawID, redactSecrets, true)
	for _, rawLine := range bytes.Split(complete, []byte{'\n'}) {
		if err := ps.processLine(rawLine); err != nil {
			// Malformed tail line: safely fall back to full file parse.
			return nil, 0, false
		}
	}
	ps.flushTurn()

	// If session_meta in the tail changed RawSessionID/GlobalID, fall back cleanly.
	if ps.sess.GlobalID != globalID {
		return nil, 0, false
	}

	if len(ps.sess.Turns) == 0 {
		return nil, newOffset, true
	}

	nextIdx := summary.LastTurnIndex
	for i := range ps.sess.Turns {
		nextIdx++
		ps.sess.Turns[i].TurnIndex = nextIdx
	}

	touched := make([]string, 0, len(ps.fileSet))
	for fp := range ps.fileSet {
		touched = append(touched, fp)
	}
	updatedMs := ps.sess.UpdatedAtMs
	if updatedMs == 0 {
		updatedMs = info.ModTime().UnixMilli()
	}

	return &TailAppend{
		GlobalID: globalID,
		NewTurns: ps.sess.Turns,
		Meta: store.SessionUpdateMeta{
			UpdatedAtMs:  updatedMs,
			Models:       ps.sess.Models,
			TouchedFiles: touched,
			Title:        ps.sess.Title,
			GitBranch:    ps.sess.GitBranch,
			ProjectPath:  ps.sess.ProjectPath,
			ProjectName:  ps.sess.ProjectName,
		},
	}, newOffset, true
}

func parseJSONSessionFile(path, tool string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) (*protocol.CanonicalSession, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var obj map[string]any
	if err := json.Unmarshal(data, &obj); err != nil {
		return nil, err
	}

	rawID := firstString(obj, "sessionId", "session_id", "id")
	if rawID == "" {
		rawID = deriveRawSessionID(path, tool)
	}
	sess := &protocol.CanonicalSession{
		GlobalID:     id.NodeID + ":" + tool + ":" + rawID,
		RawSessionID: rawID,
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		Platform:     id.Platform,
		Tool:         tool,
		ProjectPath:  extractProjectPath(obj),
		GitBranch:    firstString(obj, "gitBranch", "git_branch", "branch"),
		Title:        firstString(obj, "title", "summary", "name"),
		Models:       []string{},
		TouchedFiles: []string{},
		Turns:        []protocol.CanonicalTurn{},
	}
	sess.ProjectName = projectNameFromPath(sess.ProjectPath)
	updateSessionBounds(sess, extractTimestampMs(obj))

	modelSet := make(map[string]bool)
	fileSet := make(map[string]bool)
	if m := extractModel(obj); m != "" {
		modelSet[m] = true
		sess.Models = append(sess.Models, m)
	}

	msgs, _ := obj["messages"].([]any)
	if msgs == nil {
		msgs, _ = obj["history"].([]any)
	}
	var cur *protocol.CanonicalTurn
	flush := func() {
		if cur == nil {
			return
		}
		if cur.UserText != "" || cur.AssistantText != "" || len(cur.ToolSummary) > 0 {
			cur.UserText = SanitizeText(cur.UserText, redactSecrets)
			cur.AssistantText = SanitizeText(cur.AssistantText, redactSecrets)
			cur.TurnIndex = len(sess.Turns) + 1
			sess.Turns = append(sess.Turns, *cur)
		}
		cur = nil
	}

	for _, rawMsg := range msgs {
		m, ok := rawMsg.(map[string]any)
		if !ok {
			continue
		}
		ts := extractTimestampMs(m)
		updateSessionBounds(sess, ts)
		if mdl := extractModel(m); mdl != "" && !modelSet[mdl] {
			modelSet[mdl] = true
			sess.Models = append(sess.Models, mdl)
		}
		role := extractRole(m)
		txt := extractMessageText(m)
		tools := extractToolSummaries(m, fileSet)

		if role == "user" {
			if cur != nil && (cur.UserText != "" || cur.AssistantText != "") {
				flush()
			}
			if cur == nil {
				cur = &protocol.CanonicalTurn{TimestampMs: ts}
			}
			cur.UserText = appendLine(cur.UserText, txt)
		} else if role == "assistant" {
			if cur == nil {
				cur = &protocol.CanonicalTurn{TimestampMs: ts}
			}
			cur.AssistantText = appendLine(cur.AssistantText, txt)
			cur.ToolSummary = append(cur.ToolSummary, tools...)
		}
	}
	flush()

	for f := range fileSet {
		sess.TouchedFiles = append(sess.TouchedFiles, f)
	}
	if len(sess.Turns) == 0 && sess.Title == "" {
		return nil, nil
	}
	if sess.Title == "" {
		sess.Title = deriveTitleFromTurns(sess.Turns, rawID)
	}
	mtimeMs := info.ModTime().UnixMilli()
	if sess.StartedAtMs == 0 {
		sess.StartedAtMs = mtimeMs
	}
	if sess.UpdatedAtMs == 0 {
		sess.UpdatedAtMs = mtimeMs
	}
	sess.TurnCount = len(sess.Turns)
	sess.NormalizeSlices()
	return sess, nil
}

func parseAiderMarkdown(path string, id *protocol.NodeIdentity, info os.FileInfo, redactSecrets bool) (*protocol.CanonicalSession, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	rawID := deriveRawSessionID(path, protocol.ToolAider)
	projectPath := filepath.Dir(path)
	turns := make([]protocol.CanonicalTurn, 0)
	var cur *protocol.CanonicalTurn
	flush := func() {
		if cur != nil && (cur.UserText != "" || cur.AssistantText != "") {
			cur.UserText = SanitizeText(cur.UserText, redactSecrets)
			cur.AssistantText = SanitizeText(cur.AssistantText, redactSecrets)
			cur.TurnIndex = len(turns) + 1
			turns = append(turns, *cur)
		}
		cur = nil
	}
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(line, "#### ") {
			if cur != nil && (cur.UserText != "" || cur.AssistantText != "") {
				flush()
			}
			cur = &protocol.CanonicalTurn{
				TimestampMs: info.ModTime().UnixMilli(),
				UserText:    strings.TrimPrefix(line, "#### "),
			}
		} else if cur != nil && !strings.HasPrefix(line, "# aider chat started") {
			cur.AssistantText = appendLine(cur.AssistantText, line)
		}
	}
	flush()
	if len(turns) == 0 {
		return nil, nil
	}
	mtimeMs := info.ModTime().UnixMilli()
	sess := &protocol.CanonicalSession{
		GlobalID:     id.NodeID + ":" + protocol.ToolAider + ":" + rawID,
		RawSessionID: rawID,
		NodeID:       id.NodeID,
		NodeName:     id.NodeName,
		Platform:     id.Platform,
		Tool:         protocol.ToolAider,
		ProjectPath:  projectPath,
		ProjectName:  projectNameFromPath(projectPath),
		Title:        deriveTitleFromTurns(turns, rawID),
		Models:       []string{},
		TouchedFiles: []string{},
		StartedAtMs:  mtimeMs,
		UpdatedAtMs:  mtimeMs,
		TurnCount:    len(turns),
		Turns:        turns,
	}
	sess.NormalizeSlices()
	return sess, nil
}

func deriveRawSessionID(path, tool string) string {
	base := filepath.Base(path)
	if tool == protocol.ToolAntigravity {
		// ~/.gemini/antigravity/brain/<conv-id>/.system_generated/logs/transcript.jsonl
		parts := strings.Split(filepath.ToSlash(path), "/")
		for i := 0; i < len(parts)-1; i++ {
			if parts[i] == "brain" && parts[i+1] != "" {
				return parts[i+1]
			}
		}
	}
	if tool == protocol.ToolAider {
		return filepath.Base(filepath.Dir(path)) + "-" + strings.TrimSuffix(base, filepath.Ext(base))
	}
	ext := filepath.Ext(base)
	if ext != "" {
		return strings.TrimSuffix(base, ext)
	}
	return base
}

func extractRole(obj map[string]any) string {
	for _, key := range []string{"role", "sender", "author"} {
		if s, ok := obj[key].(string); ok {
			switch strings.ToLower(strings.TrimSpace(s)) {
			case "user", "human":
				return "user"
			case "assistant", "model", "ai", "gemini", "claude":
				return "assistant"
			}
		}
	}
	if msg, ok := obj["message"].(map[string]any); ok {
		return extractRole(msg)
	}
	if typ, ok := obj["type"].(string); ok {
		switch strings.ToLower(typ) {
		case "user", "human":
			return "user"
		case "assistant", "model":
			return "assistant"
		}
	}
	return ""
}

func extractMessageText(obj map[string]any) string {
	if msg, ok := obj["message"].(map[string]any); ok {
		if t := extractContentValue(msg["content"]); t != "" {
			return t
		}
	}
	for _, key := range []string{"content", "text", "prompt", "response"} {
		if t := extractContentValue(obj[key]); t != "" {
			return t
		}
	}
	return ""
}

func extractContentValue(v any) string {
	switch t := v.(type) {
	case string:
		return strings.TrimSpace(t)
	case []any:
		parts := make([]string, 0, len(t))
		for _, item := range t {
			switch it := item.(type) {
			case string:
				if strings.TrimSpace(it) != "" {
					parts = append(parts, strings.TrimSpace(it))
				}
			case map[string]any:
				typ := strings.ToLower(firstString(it, "type"))
				if typ == "text" || typ == "input_text" || typ == "output_text" || typ == "" {
					if txt := firstString(it, "text", "content"); txt != "" {
						parts = append(parts, txt)
					}
				}
			}
		}
		return strings.Join(parts, "\n")
	case map[string]any:
		if txt := firstString(t, "text", "content"); txt != "" {
			return txt
		}
		if parts, ok := t["parts"]; ok {
			return extractContentValue(parts)
		}
		if content, ok := t["content"]; ok {
			return extractContentValue(content)
		}
	}
	return ""
}

func extractToolSummaries(obj map[string]any, fileSet map[string]bool) []string {
	var out []string
	var scan func(v any, allowUntyped bool)
	scan = func(v any, allowUntyped bool) {
		arr, ok := v.([]any)
		if !ok {
			return
		}
		for _, item := range arr {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			typ := strings.ToLower(firstString(m, "type"))
			if typ == "tool_use" || typ == "tool_call" || typ == "function_call" || (allowUntyped && typ == "") {
				name := firstString(m, "name", "tool_name", "tool")
				if name != "" {
					out = append(out, summarizeToolCall(name, firstNonNil(m["input"], m["args"], m["arguments"]), fileSet))
				}
			}
		}
	}
	if msg, ok := obj["message"].(map[string]any); ok {
		scan(msg["content"], false)
		scan(msg["tool_calls"], true)
	}
	scan(obj["content"], false)
	scan(obj["tool_calls"], true)
	return out
}

func summarizeToolCall(name string, input any, fileSet map[string]bool) string {
	var args map[string]any
	switch t := input.(type) {
	case map[string]any:
		args = t
	case string:
		_ = json.Unmarshal([]byte(t), &args)
	}
	if args != nil {
		for _, k := range []string{"file_path", "path", "target_file", "Path", "AbsolutePath"} {
			if rawFP, ok := args[k].(string); ok {
				fp := unquoteJSONStr(rawFP)
				if fp != "" {
					fileSet[fp] = true
					return fmt.Sprintf("%s %s", strings.ToLower(name), fp)
				}
			}
		}
		for _, k := range []string{"command", "CommandLine", "cmd"} {
			if rawCmd, ok := args[k].(string); ok {
				cmd := unquoteJSONStr(rawCmd)
				if cmd != "" {
					runes := []rune(cmd)
					if len(runes) > 80 {
						cmd = string(runes[:80]) + "..."
					}
					return fmt.Sprintf("run %s", cmd)
				}
			}
		}
	}
	return strings.ToLower(name)
}

func extractProjectPath(obj map[string]any) string {
	if p := firstString(obj, "cwd", "project_path", "projectPath", "workspace", "workspacePath", "repo_path"); p != "" {
		return p
	}
	if meta, ok := obj["metadata"].(map[string]any); ok {
		return firstString(meta, "cwd", "project_path", "workspace")
	}
	return ""
}

func extractModel(obj map[string]any) string {
	if m := firstString(obj, "model", "model_name", "modelName"); m != "" {
		return m
	}
	if msg, ok := obj["message"].(map[string]any); ok {
		return firstString(msg, "model")
	}
	return ""
}

func extractTimestampMs(obj map[string]any) int64 {
	for _, k := range []string{"timestamp_ms", "timestampMs", "updated_at_ms", "created_at_ms", "ts", "timestamp", "createdAt", "updatedAt", "created_at", "updated_at"} {
		v, ok := obj[k]
		if !ok || v == nil {
			continue
		}
		if ms := parseAnyTimestampMs(v); ms > 0 {
			return ms
		}
	}
	return 0
}

func parseAnyTimestampMs(v any) int64 {
	switch t := v.(type) {
	case float64:
		if t <= 0 {
			return 0
		}
		if t < 1e11 { // seconds
			return int64(t * 1000)
		}
		return int64(t)
	case int64:
		if t <= 0 {
			return 0
		}
		if t < 1e11 {
			return t * 1000
		}
		return t
	case string:
		s := strings.TrimSpace(t)
		if s == "" {
			return 0
		}
		for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02 15:04:05"} {
			if parsed, err := time.Parse(layout, s); err == nil {
				return parsed.UnixMilli()
			}
		}
	}
	return 0
}

func firstString(obj map[string]any, keys ...string) string {
	for _, k := range keys {
		if s, ok := obj[k].(string); ok {
			if tr := strings.TrimSpace(s); tr != "" {
				return tr
			}
		}
	}
	return ""
}

func projectNameFromPath(p string) string {
	p = strings.TrimSpace(strings.ReplaceAll(p, "\\", "/"))
	p = strings.TrimRight(p, "/")
	if p == "" {
		return ""
	}
	if idx := strings.LastIndexByte(p, '/'); idx >= 0 {
		return p[idx+1:]
	}
	return p
}

func updateSessionBounds(s *protocol.CanonicalSession, ts int64) {
	if ts <= 0 {
		return
	}
	if s.StartedAtMs == 0 || ts < s.StartedAtMs {
		s.StartedAtMs = ts
	}
	if ts > s.UpdatedAtMs {
		s.UpdatedAtMs = ts
	}
}

func deriveTitleFromTurns(turns []protocol.CanonicalTurn, fallback string) string {
	for _, t := range turns {
		txt := strings.TrimSpace(t.UserText)
		if txt == "" {
			continue
		}
		if idx := strings.IndexByte(txt, '\n'); idx >= 0 {
			txt = txt[:idx]
		}
		runes := []rune(txt)
		if len(runes) > 80 {
			return string(runes[:80]) + "..."
		}
		return txt
	}
	for _, t := range turns {
		txt := strings.TrimSpace(t.AssistantText)
		if txt == "" {
			continue
		}
		if idx := strings.IndexByte(txt, '\n'); idx >= 0 {
			txt = txt[:idx]
		}
		runes := []rune(txt)
		if len(runes) > 80 {
			return string(runes[:80]) + "..."
		}
		return txt
	}
	return fallback
}

func appendLine(existing, add string) string {
	if add == "" {
		return existing
	}
	if existing == "" {
		return add
	}
	return existing + "\n" + add
}

func firstNonNil(values ...any) any {
	for _, v := range values {
		if v != nil {
			return v
		}
	}
	return nil
}

func unquoteJSONStr(raw string) string {
	tr := strings.TrimSpace(raw)
	if len(tr) >= 2 && tr[0] == '"' && tr[len(tr)-1] == '"' {
		var out string
		if err := json.Unmarshal([]byte(tr), &out); err == nil {
			return out
		}
	}
	return tr
}

func cleanAntigravityUserInput(raw string) string {
	if raw == "" {
		return ""
	}
	if matches := reAGUserReq.FindAllStringSubmatch(raw, -1); len(matches) > 0 {
		parts := make([]string, 0, len(matches))
		for _, m := range matches {
			if len(m) >= 2 {
				if inner := strings.TrimSpace(m[1]); inner != "" {
					parts = append(parts, inner)
				}
			}
		}
		if len(parts) > 0 {
			return strings.Join(parts, "\n\n")
		}
	}
	s := reAGMeta.ReplaceAllString(raw, "")
	s = reAGSettings.ReplaceAllString(s, "")
	return strings.TrimSpace(s)
}

func extractAGWorkspacePath(content string) string {
	idx := strings.Index(content, "Active Workspaces:")
	if idx < 0 {
		return ""
	}
	tail := content[idx+len("Active Workspaces:"):]
	for _, rawLine := range strings.Split(tail, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "- /") {
			if p := strings.TrimSpace(strings.TrimPrefix(line, "- ")); p != "" {
				return p
			}
		} else if !strings.HasPrefix(line, "-") {
			break
		}
	}
	return ""
}

func isCodexBoilerplateText(s string) bool {
	low := strings.ToLower(strings.TrimSpace(s))
	if low == "" {
		return true
	}
	for _, pre := range codexBloatPre {
		if strings.HasPrefix(low, pre) {
			return true
		}
	}
	return false
}

func stripCodexBoilerplateFromObj(obj map[string]any) string {
	var raw any
	if msg, ok := obj["message"].(map[string]any); ok && msg["content"] != nil {
		raw = msg["content"]
	} else {
		raw = firstNonNil(obj["content"], obj["text"], obj["message"])
	}
	if arr, ok := raw.([]any); ok {
		kept := make([]string, 0, len(arr))
		for _, item := range arr {
			if m, ok := item.(map[string]any); ok {
				typ := strings.ToLower(firstString(m, "type"))
				if typ == "tool_use" || typ == "tool_result" {
					continue
				}
				txt := firstString(m, "text", "content")
				if !isCodexBoilerplateText(txt) {
					kept = append(kept, strings.TrimSpace(txt))
				}
			} else if s, ok := item.(string); ok && !isCodexBoilerplateText(s) {
				kept = append(kept, strings.TrimSpace(s))
			}
		}
		return strings.Join(kept, "\n")
	}
	txt := extractMessageText(obj)
	if isCodexBoilerplateText(txt) {
		return ""
	}
	return txt
}

var (
	tokPayloadKey       = []byte(`"payload"`)
	tokTypeKey          = []byte(`"type"`)
	tokMsgVal           = []byte(`"message"`)
	tokResponseItem     = []byte(`"response_item"`)
	tokEventMsg         = []byte(`"event_msg"`)
	tokFnCallOutput     = []byte(`"function_call_output"`)
	tokCustomCallOutput = []byte(`"custom_tool_call_output"`)
	tokReasoning        = []byte(`"reasoning"`)
	tokGhostSnapshot    = []byte(`"ghost_snapshot"`)
	tokTokenCount       = []byte(`"token_count"`)
	tokAgentReasoning   = []byte(`"agent_reasoning"`)
	tokUserMsg          = []byte(`"user_message"`)
	tokAgentMsg         = []byte(`"agent_message"`)
	tokGeneric          = []byte(`"GENERIC"`)
	tokSystemMsg        = []byte(`"SYSTEM_MESSAGE"`)
	tokActiveWorkspaces = []byte(`Active Workspaces:`)
	tokUserInput        = []byte(`"USER_INPUT"`)
	tokPlannerResp      = []byte(`"PLANNER_RESPONSE"`)
	tokToolCall         = []byte(`"TOOL_CALL"`)
	tokSessionID        = []byte(`"session_id"`)
	tokSessionIDCamel   = []byte(`"sessionId"`)
	tokCwd              = []byte(`"cwd"`)
	tokGitBranch        = []byte(`"gitBranch"`)
	tokModel            = []byte(`"model"`)
	tokTimestampMs      = []byte(`"timestamp_ms"`)
	tokTimestampMsCamel = []byte(`"timestampMs"`)
	tokTimestamp        = []byte(`"timestamp"`)
	tokCreatedAt        = []byte(`"created_at"`)
)

func fastSkipJSONLLine(line []byte, tool string, sawResponseItemMsg, hasProjectPath bool) bool {
	switch tool {
	case protocol.ToolCodex:
		// Never skip lines that might contain a chat message or session_meta.
		if bytes.Contains(line, tokMsgVal) {
			return false
		}
		if bytes.Contains(line, tokResponseItem) {
			if matchJSONPayloadType(line, tokFnCallOutput, tokCustomCallOutput, tokReasoning, tokGhostSnapshot) {
				return true
			}
		} else if bytes.Contains(line, tokEventMsg) {
			if matchJSONPayloadType(line, tokTokenCount, tokAgentReasoning) {
				return true
			}
			if sawResponseItemMsg && matchJSONPayloadType(line, tokUserMsg, tokAgentMsg) {
				if !bytes.Contains(line, tokSessionID) && !bytes.Contains(line, tokSessionIDCamel) &&
					!bytes.Contains(line, tokCwd) && !bytes.Contains(line, tokGitBranch) && !bytes.Contains(line, tokModel) {
					return true
				}
			}
		}
	case protocol.ToolAntigravity:
		if bytes.Contains(line, tokUserInput) || bytes.Contains(line, tokPlannerResp) || bytes.Contains(line, tokToolCall) {
			return false
		}
		if matchTopLevelType(line, tokGeneric) {
			return true
		}
		if matchTopLevelType(line, tokSystemMsg) && (hasProjectPath || !bytes.Contains(line, tokActiveWorkspaces)) {
			return true
		}
	}
	return false
}

// matchTopLevelType checks whether the top-level `"type"` field near the start
// of line equals want (quoted JSON string token).
func matchTopLevelType(line []byte, want []byte) bool {
	limit := len(line)
	if limit > 256 {
		limit = 256
	}
	prefix := line[:limit]
	idx := bytes.Index(prefix, tokTypeKey)
	if idx < 0 {
		return false
	}
	rest := skipJSONWS(prefix[idx+len(tokTypeKey):])
	if len(rest) == 0 || rest[0] != ':' {
		return false
	}
	rest = skipJSONWS(rest[1:])
	return bytes.HasPrefix(rest, want)
}

// matchJSONPayloadType checks whether `"payload":{"type":<val>...}` matches any want token.
func matchJSONPayloadType(line []byte, wants ...[]byte) bool {
	idx := bytes.Index(line, tokPayloadKey)
	if idx < 0 {
		return false
	}
	rest := skipJSONWS(line[idx+len(tokPayloadKey):])
	if len(rest) == 0 || rest[0] != ':' {
		return false
	}
	rest = skipJSONWS(rest[1:])
	if len(rest) == 0 || rest[0] != '{' {
		return false
	}
	rest = skipJSONWS(rest[1:])
	if !bytes.HasPrefix(rest, tokTypeKey) {
		return false
	}
	rest = skipJSONWS(rest[len(tokTypeKey):])
	if len(rest) == 0 || rest[0] != ':' {
		return false
	}
	rest = skipJSONWS(rest[1:])
	for _, w := range wants {
		if bytes.HasPrefix(rest, w) {
			return true
		}
	}
	return false
}

func skipJSONWS(b []byte) []byte {
	i := 0
	for i < len(b) && (b[i] == ' ' || b[i] == '\t' || b[i] == '\r' || b[i] == '\n') {
		i++
	}
	return b[i:]
}

func fastExtractTimestampMs(line []byte) int64 {
	limit := len(line)
	if limit > 256 {
		limit = 256
	}
	prefix := line[:limit]
	for _, key := range [][]byte{tokTimestampMs, tokTimestampMsCamel, tokTimestamp, tokCreatedAt} {
		idx := bytes.Index(prefix, key)
		if idx < 0 {
			continue
		}
		rest := skipJSONWS(prefix[idx+len(key):])
		if len(rest) == 0 || rest[0] != ':' {
			continue
		}
		rest = skipJSONWS(rest[1:])
		if len(rest) == 0 {
			continue
		}
		if rest[0] == '"' {
			end := bytes.IndexByte(rest[1:], '"')
			if end > 0 {
				return parseAnyTimestampMs(string(rest[1 : 1+end]))
			}
			continue
		}
		j := 0
		for j < len(rest) && ((rest[j] >= '0' && rest[j] <= '9') || rest[j] == '.') {
			j++
		}
		if j > 0 {
			if f, err := strconv.ParseFloat(string(rest[:j]), 64); err == nil {
				return parseAnyTimestampMs(f)
			}
		}
	}
	return 0
}
