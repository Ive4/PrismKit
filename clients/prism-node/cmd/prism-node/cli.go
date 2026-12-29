// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/gateway"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/skill"
)

// isSessionsBinaryName reports whether argv[0] invokes the prism-sessions CLI alias.
func isSessionsBinaryName(argv0 string) bool {
	norm := strings.ReplaceAll(strings.TrimSpace(argv0), `\`, "/")
	base := strings.ToLower(path.Base(norm))
	base = strings.TrimSuffix(base, ".exe")
	base = strings.TrimSuffix(base, ".cmd")
	return base == "prism-sessions"
}

type parsedCLIOptions struct {
	positionals []string
	values      map[string]string
	flags       map[string]bool
}

func parseFlexibleOptions(args []string) parsedCLIOptions {
	res := parsedCLIOptions{
		values: make(map[string]string),
		flags:  make(map[string]bool),
	}
	boolFlags := map[string]bool{
		"no-flush": true,
		"no_flush": true,
		"json":     true,
		"full":     true,
		"all":      true,
	}
	for i := 0; i < len(args); {
		arg := args[i]
		if strings.HasPrefix(arg, "--") {
			rawKey := arg[2:]
			if eq := strings.IndexByte(rawKey, '='); eq >= 0 {
				res.values[rawKey[:eq]] = rawKey[eq+1:]
				i++
				continue
			}
			if boolFlags[rawKey] {
				res.flags[rawKey] = true
				i++
				continue
			}
			if i+1 < len(args) && !strings.HasPrefix(args[i+1], "--") {
				res.values[rawKey] = args[i+1]
				i += 2
				continue
			}
			res.flags[rawKey] = true
			i++
		} else {
			res.positionals = append(res.positionals, arg)
			i++
		}
	}
	return res
}

func parseSinceDays(raw string) int {
	lower := strings.ToLower(strings.TrimSpace(raw))
	switch lower {
	case "today", "1d":
		return 1
	case "yesterday", "2d":
		return 2
	case "week", "7d":
		return 7
	case "month", "30d":
		return 30
	case "all", "0", "0d", "":
		return 0
	default:
		stripped := strings.TrimSuffix(lower, "d")
		v, err := strconv.Atoi(stripped)
		if err != nil || v < 0 {
			return 0
		}
		return v
	}
}

type cliEnv struct {
	dataDir      string
	homeDir      string
	localAppData string
	gatewayPort  int // 0 = auto from config
	execPath     string
}

func executeSessionsCLI(args []string, env cliEnv, stdout, stderr io.Writer) int {
	wantsJSON := false
	cleanArgs := make([]string, 0, len(args))
	for _, a := range args {
		if a == "--json" {
			wantsJSON = true
			continue
		}
		cleanArgs = append(cleanArgs, a)
	}
	cmd := "help"
	var tail []string
	if len(cleanArgs) > 0 {
		cmd = strings.ToLower(strings.TrimSpace(cleanArgs[0]))
		tail = cleanArgs[1:]
	}

	writeOut := func(s string) {
		_, _ = fmt.Fprintln(stdout, s)
	}
	writeJSONVal := func(v any) {
		b, err := json.Marshal(v)
		if err != nil {
			_, _ = fmt.Fprintf(stdout, `{"ok":false,"error":%q}`+"\n", err.Error())
			return
		}
		writeOut(string(b))
	}
	writeErr := func(msg string, code int) int {
		if wantsJSON {
			writeJSONVal(map[string]any{"ok": false, "error": msg})
		} else {
			_, _ = fmt.Fprintln(stderr, msg)
		}
		return code
	}

	opts := parseFlexibleOptions(tail)
	dataDir := env.dataDir
	if v := strings.TrimSpace(opts.values["data-dir"]); v != "" {
		dataDir = v
	}
	if strings.TrimSpace(dataDir) == "" {
		dataDir = protocol.DefaultDataDir()
	}
	homeDir := env.homeDir
	if v := strings.TrimSpace(opts.values["home-dir"]); v != "" {
		homeDir = v
	}
	localAppData := env.localAppData

	cfg, _ := config.Load(dataDir)
	if cfg == nil {
		cfg = config.DefaultConfig()
	}
	gwPort := cfg.GatewayPort
	if env.gatewayPort > 0 {
		gwPort = env.gatewayPort
	}
	if v := strings.TrimSpace(opts.values["gateway-port"]); v != "" {
		if p, err := strconv.Atoi(v); err == nil && p > 0 {
			gwPort = p
		}
	}

	openFallbackHub := func() (*hub.Hub, error) {
		return hub.New(hub.Options{
			DataDir:         dataDir,
			HomeDir:         homeDir,
			LocalAppData:    localAppData,
			DisableUDP:      true,
			DisableAutoSync: true,
		})
	}

	handleGWError := func(status int, body []byte) int {
		if wantsJSON {
			if len(body) > 0 {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				writeJSONVal(map[string]any{"ok": false, "error": fmt.Sprintf("Gateway returned HTTP %d", status)})
			}
			return 1
		}
		var er struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(body, &er) == nil && er.Error != "" {
			_, _ = fmt.Fprintln(stderr, er.Error)
		} else {
			_, _ = fmt.Fprintf(stderr, "Gateway returned HTTP %d\n", status)
		}
		return 1
	}

	switch cmd {
	case "help", "-h", "--help":
		text := sessionsCLIHelpText()
		if wantsJSON {
			writeJSONVal(map[string]any{"ok": true, "help": text})
		} else {
			writeOut(text)
		}
		return 0

	case "install-cli":
		execPath := strings.TrimSpace(opts.values["bin"])
		if execPath == "" {
			execPath = env.execPath
		}
		paths, err := skill.InstallCLI(execPath, homeDir, localAppData)
		if err != nil {
			return writeErr("Failed to install CLI: "+err.Error(), 1)
		}
		if wantsJSON {
			primary := ""
			if len(paths) > 0 {
				primary = paths[0]
			}
			writeJSONVal(map[string]any{"ok": true, "path": primary, "paths": paths})
		} else {
			writeOut("Installed CLI:\n" + strings.Join(paths, "\n"))
		}
		return 0

	case "install-skill":
		paths, err := skill.InstallSkill(homeDir)
		if err != nil {
			return writeErr("Failed to install skill: "+err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(map[string]any{"ok": true, "paths": paths})
		} else {
			writeOut("Installed Skill:\n" + strings.Join(paths, "\n"))
		}
		return 0

	case "status":
		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodGet, "/v1/sessions/status", 5*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				var st gateway.StatusResponse
				if json.Unmarshal(body, &st) == nil {
					writeOut(formatStatusText(st))
				} else {
					writeOut(strings.TrimSpace(string(body)))
				}
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()
		st := h.GatewayStatus(context.Background())
		st.Mode = "direct_fallback"
		st.GatewayPort = gwPort
		if wantsJSON {
			writeJSONVal(st)
		} else {
			writeOut(formatStatusText(st))
		}
		return 0

	case "sync":
		fullScan := opts.flags["full"]
		target := "/v1/sessions/sync"
		if fullScan {
			target = "/v1/sessions/sync?full=1"
		}
		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodPost, target, 20*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else if fullScan {
				writeOut("Full sync completed via gateway.")
			} else {
				writeOut("Sync completed via gateway.")
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()
		synced, err := h.SyncAllNodes(context.Background(), false, fullScan)
		if err != nil {
			return writeErr("Sync failed: "+err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(map[string]any{
				"ok":              true,
				"synced_sessions": synced,
				"full":            fullScan,
				"mode":            "direct_fallback",
			})
		} else {
			writeOut(fmt.Sprintf("Synced %d sessions (direct fallback).", synced))
		}
		return 0

	case "digest", "search":
		query := strings.Join(opts.positionals, " ")
		var tools []string
		for _, raw := range strings.Split(opts.values["tool"], ",") {
			if t := strings.ToLower(strings.TrimSpace(raw)); t != "" {
				tools = append(tools, t)
			}
		}
		rawNode := strings.TrimSpace(opts.values["node"])
		project := strings.TrimSpace(opts.values["project"])
		days := 0
		if v := strings.TrimSpace(opts.values["days"]); v != "" {
			if parsed, err := strconv.Atoi(v); err == nil && parsed > 0 {
				days = parsed
			}
		} else if sv := strings.TrimSpace(opts.values["since"]); sv != "" {
			days = parseSinceDays(sv)
		}
		limit := 20
		if v := strings.TrimSpace(opts.values["limit"]); v != "" {
			if parsed, err := strconv.Atoi(v); err == nil && parsed > 0 {
				limit = parsed
			}
		}
		noFlush := opts.flags["no-flush"] || opts.flags["no_flush"]

		q := url.Values{}
		q.Set("q", query)
		q.Set("days", strconv.Itoa(days))
		q.Set("limit", strconv.Itoa(limit))
		if len(tools) > 0 {
			q.Set("tool", strings.Join(tools, ","))
		}
		if rawNode != "" {
			q.Set("node", rawNode)
		}
		if project != "" {
			q.Set("project", project)
		}
		if noFlush {
			q.Set("no_flush", "1")
		}
		target := "/v1/sessions/" + cmd + "?" + q.Encode()

		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodGet, target, 10*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				var resp gateway.DigestResponse
				if json.Unmarshal(body, &resp) == nil {
					writeOut(formatDigestText(resp))
				} else {
					writeOut(strings.TrimSpace(string(body)))
				}
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()

		digest := h.GatewayDigest(context.Background(), gateway.QueryFilter{
			Query:   query,
			NodeID:  rawNode,
			Tools:   tools,
			Project: project,
			Days:    days,
			Limit:   limit,
		}, !noFlush)
		if wantsJSON {
			writeJSONVal(digest)
		} else {
			writeOut(formatDigestText(digest))
		}
		return 0

	case "outline":
		if len(opts.positionals) == 0 || strings.TrimSpace(opts.positionals[0]) == "" {
			return writeErr("Usage: prism-sessions outline <global_id> [--json]", 2)
		}
		id := strings.TrimSpace(opts.positionals[0])
		q := url.Values{}
		q.Set("id", id)
		target := "/v1/sessions/outline?" + q.Encode()

		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodGet, target, 10*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				var out gateway.OutlineResponse
				if json.Unmarshal(body, &out) == nil {
					writeOut(formatOutlineText(&out))
				} else {
					writeOut(strings.TrimSpace(string(body)))
				}
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()
		out, found := h.GatewayOutline(context.Background(), id)
		if !found || out == nil {
			return writeErr("Session not found: "+id, 1)
		}
		if wantsJSON {
			writeJSONVal(out)
		} else {
			writeOut(formatOutlineText(out))
		}
		return 0

	case "excerpt":
		if len(opts.positionals) == 0 || strings.TrimSpace(opts.positionals[0]) == "" {
			return writeErr("Usage: prism-sessions excerpt <global_id> [--from N] [--to N] [--max-chars N] [--json]", 2)
		}
		id := strings.TrimSpace(opts.positionals[0])
		fromTurn := 1
		if v := strings.TrimSpace(opts.values["from"]); v != "" {
			if n, err := strconv.Atoi(v); err == nil {
				fromTurn = n
			}
		}
		toTurn := fromTurn + 3
		if v := strings.TrimSpace(opts.values["to"]); v != "" {
			if n, err := strconv.Atoi(v); err == nil {
				toTurn = n
			}
		}
		maxChars := 6000
		rawMax := strings.TrimSpace(opts.values["max-chars"])
		if rawMax == "" {
			rawMax = strings.TrimSpace(opts.values["max_chars"])
		}
		if rawMax != "" {
			if n, err := strconv.Atoi(rawMax); err == nil {
				maxChars = n
			}
		}

		q := url.Values{}
		q.Set("id", id)
		q.Set("from", strconv.Itoa(fromTurn))
		q.Set("to", strconv.Itoa(toTurn))
		q.Set("max_chars", strconv.Itoa(maxChars))
		target := "/v1/sessions/excerpt?" + q.Encode()

		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodGet, target, 10*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				var exc gateway.ExcerptResponse
				if json.Unmarshal(body, &exc) == nil {
					writeOut(formatExcerptText(&exc))
				} else {
					writeOut(strings.TrimSpace(string(body)))
				}
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()
		exc, found := h.GatewayExcerpt(context.Background(), id, fromTurn, toTurn, maxChars)
		if !found || exc == nil {
			return writeErr("Session not found: "+id, 1)
		}
		if wantsJSON {
			writeJSONVal(exc)
		} else {
			writeOut(formatExcerptText(exc))
		}
		return 0

	case "handoff":
		if len(opts.positionals) == 0 || strings.TrimSpace(opts.positionals[0]) == "" {
			return writeErr("Usage: prism-sessions handoff <global_id> [--last-turns N|--last N] [--json]", 2)
		}
		id := strings.TrimSpace(opts.positionals[0])
		lastTurns := 4
		rawLast := strings.TrimSpace(opts.values["last-turns"])
		if rawLast == "" {
			rawLast = strings.TrimSpace(opts.values["last_turns"])
		}
		if rawLast == "" {
			rawLast = strings.TrimSpace(opts.values["last"])
		}
		if rawLast != "" {
			if n, err := strconv.Atoi(rawLast); err == nil {
				lastTurns = n
			}
		}

		q := url.Values{}
		q.Set("id", id)
		q.Set("last_turns", strconv.Itoa(lastTurns))
		target := "/v1/sessions/handoff?" + q.Encode()

		if status, body, ok := requestLoopbackGateway(gwPort, http.MethodGet, target, 10*time.Second); ok {
			if status < 200 || status >= 300 {
				return handleGWError(status, body)
			}
			if wantsJSON {
				writeOut(strings.TrimSpace(string(body)))
			} else {
				var ho gateway.HandoffResponse
				if json.Unmarshal(body, &ho) == nil && ho.Markdown != "" {
					writeOut(ho.Markdown)
				} else {
					writeOut(strings.TrimSpace(string(body)))
				}
			}
			return 0
		}

		h, err := openFallbackHub()
		if err != nil {
			return writeErr("Unable to open session store: "+err.Error(), 1)
		}
		defer h.Close()
		ho, found := h.GatewayHandoff(context.Background(), id, lastTurns)
		if !found || ho == nil {
			return writeErr("Session not found: "+id, 1)
		}
		if wantsJSON {
			writeJSONVal(ho)
		} else {
			writeOut(ho.Markdown)
		}
		return 0

	default:
		return writeErr(fmt.Sprintf("Unknown command: %s. Run 'prism-sessions help'.", cmd), 2)
	}
}

func requestLoopbackGateway(port int, method, target string, timeout time.Duration) (status int, body []byte, ok bool) {
	if port <= 0 {
		return 0, nil, false
	}
	client := &http.Client{
		Timeout: timeout,
		Transport: &http.Transport{
			Proxy: nil,
		},
	}
	req, err := http.NewRequest(method, fmt.Sprintf("http://127.0.0.1:%d%s", port, target), nil)
	if err != nil {
		return 0, nil, false
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, nil, false
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return 0, nil, false
	}
	return resp.StatusCode, data, true
}

func sessionsCLIHelpText() string {
	return `prism-sessions — PrismNode AI Sessions Hub CLI

Usage:
  prism-sessions status [--json]
  prism-sessions sync [--full] [--json]
  prism-sessions digest [query] [--tool csv] [--node id|local] [--project name] [--days N|--since today|7d|30d] [--limit N] [--no-flush] [--json]
  prism-sessions search [query] [--tool csv] [--node id|local] [--project name] [--days N|--since today|7d|30d] [--limit N] [--no-flush] [--json]
  prism-sessions outline <global_id> [--json]
  prism-sessions excerpt <global_id> [--from N] [--to N] [--max-chars N] [--json]
  prism-sessions handoff <global_id> [--last-turns N|--last N] [--json]
  prism-sessions install-cli [--json]
  prism-sessions install-skill [--json]`
}

func formatStatusText(st gateway.StatusResponse) string {
	modeLabel := fmt.Sprintf("gateway 127.0.0.1:%d", st.GatewayPort)
	if st.Mode == "direct_fallback" {
		modeLabel = "direct fallback"
	}
	lines := []string{
		fmt.Sprintf("PrismNode AI Sessions Hub (%s, role=%s)", modeLabel, st.RoleMode),
		fmt.Sprintf("Total sessions: %d (local: %d, paired nodes: %d)", st.TotalSessionCount, st.LocalSessionCount, st.PairedNodeCount),
	}
	if len(st.CountsByTool) > 0 {
		type kv struct {
			k string
			v int
		}
		items := make([]kv, 0, len(st.CountsByTool))
		for k, v := range st.CountsByTool {
			items = append(items, kv{k: k, v: v})
		}
		sort.Slice(items, func(i, j int) bool {
			if items[i].v != items[j].v {
				return items[i].v > items[j].v
			}
			return items[i].k < items[j].k
		})
		for _, it := range items {
			lines = append(lines, fmt.Sprintf("  %s: %d", it.k, it.v))
		}
	}
	return strings.Join(lines, "\n")
}

func formatDigestText(digest gateway.DigestResponse) string {
	if len(digest.Items) == 0 {
		return "No matching sessions."
	}
	var lines []string
	if digest.TotalMatched > len(digest.Items) {
		lines = append(lines, fmt.Sprintf("Showing %d of %d matching sessions:", len(digest.Items), digest.TotalMatched))
	}
	for _, item := range digest.Items {
		proj := ""
		if item.ProjectName != "" {
			proj = " {" + item.ProjectName + "}"
		}
		lines = append(lines, fmt.Sprintf("[%s@%s]%s %s (%dt) id=%s\n  %s",
			item.Tool, item.NodeName, proj, item.Title, item.TurnCount, item.GlobalID, item.Snippet))
	}
	return strings.Join(lines, "\n")
}

func formatOutlineText(out *gateway.OutlineResponse) string {
	header := fmt.Sprintf("%s (%s @ %s)", out.Title, out.Tool, out.NodeName)
	if out.ProjectName != "" {
		header += " [" + out.ProjectName + "]"
	}
	lines := []string{header}
	for _, t := range out.Outline {
		lines = append(lines, fmt.Sprintf("#%d U: %s | A: %s", t.TurnIndex, t.UserPreview, t.AssistantPreview))
	}
	return strings.Join(lines, "\n")
}

func formatExcerptText(exc *gateway.ExcerptResponse) string {
	trunc := ""
	if exc.Truncated {
		trunc = ", truncated"
	}
	header := fmt.Sprintf("# %s (%s @ %s) [turns %d-%d%s]", exc.Title, exc.Tool, exc.NodeName, exc.FromTurn, exc.ToTurn, trunc)
	blocks := make([]string, 0, len(exc.Turns))
	for _, t := range exc.Turns {
		parts := []string{fmt.Sprintf("## Turn %d", t.TurnIndex)}
		if t.UserText != "" {
			parts = append(parts, "User: "+t.UserText)
		}
		if t.AssistantText != "" {
			parts = append(parts, "Assistant: "+t.AssistantText)
		}
		if len(t.ToolSummary) > 0 {
			parts = append(parts, "Tools: "+strings.Join(t.ToolSummary, "; "))
		}
		blocks = append(blocks, strings.Join(parts, "\n"))
	}
	return header + "\n\n" + strings.Join(blocks, "\n---\n")
}
