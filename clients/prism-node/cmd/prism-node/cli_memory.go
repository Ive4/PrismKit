// SPDX-License-Identifier: MIT
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/skill"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// isMemoryBinaryName reports whether argv[0] invokes the prism-memory CLI alias.
func isMemoryBinaryName(argv0 string) bool {
	norm := strings.ReplaceAll(strings.TrimSpace(argv0), `\`, "/")
	base := strings.ToLower(path.Base(norm))
	base = strings.TrimSuffix(base, ".exe")
	base = strings.TrimSuffix(base, ".cmd")
	return base == "prism-memory"
}

func requestLoopbackGatewayJSON(port int, method, target string, payload any, timeout time.Duration) (status int, body []byte, ok bool) {
	if port <= 0 {
		return 0, nil, false
	}
	var reader io.Reader
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return 0, nil, false
		}
		reader = bytes.NewReader(b)
	}
	client := &http.Client{
		Timeout:   timeout,
		Transport: &http.Transport{Proxy: nil},
	}
	req, err := http.NewRequest(method, fmt.Sprintf("http://127.0.0.1:%d%s", port, target), reader)
	if err != nil {
		return 0, nil, false
	}
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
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

func parseFlexibleMemoryOptions(args []string) parsedCLIOptions {
	res := parsedCLIOptions{
		values: make(map[string]string),
		flags:  make(map[string]bool),
	}
	boolFlags := map[string]bool{
		"json":               true,
		"full":               true,
		"push":               true,
		"weekly":             true,
		"mark-inbox-applied": true,
		"mark_inbox_applied": true,
		"multi-hop":          true,
		"passages":           true,
	}
	rerankValues := map[string]bool{
		"auto": true, "off": true, "true": true, "false": true,
		"1": true, "0": true, "yes": true, "no": true,
	}
	stopFlags := false
	for i := 0; i < len(args); {
		arg := args[i]
		if !stopFlags && arg == "--" {
			stopFlags = true
			i++
			continue
		}
		if !stopFlags && strings.HasPrefix(arg, "--") {
			rawKey := arg[2:]
			if eq := strings.IndexByte(rawKey, '='); eq >= 0 {
				res.values[rawKey[:eq]] = rawKey[eq+1:]
				i++
				continue
			}
			if rawKey == "rerank" {
				if i+1 < len(args) && rerankValues[strings.ToLower(strings.TrimSpace(args[i+1]))] {
					res.values[rawKey] = args[i+1]
					i += 2
				} else {
					res.flags[rawKey] = true
					i++
				}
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

func executeMemoryCLI(args []string, env cliEnv, stdout, stderr io.Writer) int {
	wantsJSON := false
	cleanArgs := make([]string, 0, len(args))
	afterDoubleDash := false
	for _, a := range args {
		if a == "--" && !afterDoubleDash {
			afterDoubleDash = true
			cleanArgs = append(cleanArgs, a)
			continue
		}
		if !afterDoubleDash && a == "--json" {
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

	writeOut := func(s string) { _, _ = fmt.Fprintln(stdout, s) }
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

	opts := parseFlexibleMemoryOptions(tail)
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
	configuredVaultPath := strings.TrimSpace(cfg.Memory.VaultPath)
	explicitVault := strings.TrimSpace(opts.values["vault"])
	envVaultPath := strings.TrimSpace(os.Getenv("PRISM_MEMORY_VAULT"))
	pointsToAlternateVault := false
	if explicitVault != "" {
		cfg.Memory.VaultPath = explicitVault
		pointsToAlternateVault = true
	} else if envVaultPath != "" && memory.VaultExists(envVaultPath) {
		cfg.Memory.VaultPath = envVaultPath
		if configuredVaultPath == "" {
			pointsToAlternateVault = true
		} else {
			envNorm := normalizeVaultComparePath(envVaultPath)
			cfgNorm := normalizeVaultComparePath(configuredVaultPath)
			pointsToAlternateVault = envNorm != cfgNorm
		}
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

	// Only talk to the loopback gateway when neither --vault nor PRISM_MEMORY_VAULT redirects to another vault.
	allowGateway := !pointsToAlternateVault

	openFallback := func() (*memory.Service, func()) {
		var ss *store.Store
		if s, err := store.Open(filepath.Join(dataDir, "hub.sqlite")); err == nil {
			ss = s
		}
		svc, err := memory.NewService(dataDir, cfg.Memory, ss, nil)
		if err != nil {
			if ss != nil {
				_ = ss.Close()
			}
			return nil, nil
		}
		cleanup := func() {
			_ = svc.Close()
			if ss != nil {
				_ = ss.Close()
			}
		}
		return svc, cleanup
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
		text := memoryCLIHelpText()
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
		paths, err := skill.InstallMemoryCLI(execPath, homeDir, localAppData)
		if err != nil {
			return writeErr("Failed to install prism-memory CLI: "+err.Error(), 1)
		}
		if wantsJSON {
			primary := ""
			if len(paths) > 0 {
				primary = paths[0]
			}
			writeJSONVal(map[string]any{"ok": true, "path": primary, "paths": paths})
		} else {
			writeOut("Installed prism-memory CLI:\n" + strings.Join(paths, "\n"))
		}
		return 0

	case "install-skill":
		vaultPath := strings.TrimSpace(cfg.Memory.VaultPath)
		if !memory.VaultExists(vaultPath) {
			return writeErr("Vault directory not found: "+vaultPath, 1)
		}
		customPath := strings.TrimSpace(opts.values["custom"])
		var summary memory.WikiSkillSummary
		var err error
		if customPath != "" {
			summary, err = memory.ImportCustomWikiSkill(vaultPath, customPath, strings.TrimSpace(opts.values["skill"]))
		} else {
			source := firstNonEmpty(opts.values["source"], cfg.Memory.WikiSkillSource)
			skillName := opts.values["skill"]
			if _, ok := opts.values["skill"]; !ok {
				skillName = cfg.Memory.WikiSkillName
			}
			summary, err = memory.SyncWikiSkill(context.Background(), vaultPath, source, skillName)
		}
		if err != nil {
			return writeErr("Failed to sync Wiki Skill: "+err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(summary)
		} else {
			writeOut("Synced Wiki Skill to Vault: " + summary.AbsolutePath)
		}
		return 0

	case "status":
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/status", nil, 5*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var st memory.StatusSummary
					if json.Unmarshal(body, &st) == nil {
						writeOut(formatMemoryStatusText(st))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		st := svc.Status()
		if wantsJSON {
			writeJSONVal(st)
		} else {
			writeOut(formatMemoryStatusText(st))
		}
		return 0

	case "reindex":
		full := opts.flags["full"]
		if allowGateway {
			target := "/v1/memory/reindex"
			if full {
				target += "?full=1"
			}
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, target, nil, 60*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var res memory.ReindexResult
					if json.Unmarshal(body, &res) == nil {
						writeOut(fmt.Sprintf("Reindexed %d note(s), removed %d, total %d.", res.Indexed, res.Removed, res.Total))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		res, err := svc.Reindex(full)
		if err != nil {
			return writeErr(err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(res)
		} else {
			writeOut(fmt.Sprintf("Reindexed %d note(s), removed %d, total %d.", res.Indexed, res.Removed, res.Total))
		}
		return 0

	case "context":
		project := strings.TrimSpace(opts.values["project"])
		maxChars := 8000
		if raw := firstNonEmpty(opts.values["max-chars"], opts.values["max_chars"]); raw != "" {
			if n, err := strconv.Atoi(raw); err == nil && n > 0 {
				maxChars = n
			}
		}
		if allowGateway {
			q := url.Values{}
			q.Set("max_chars", strconv.Itoa(maxChars))
			if project != "" {
				q.Set("project", project)
			}
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/context?"+q.Encode(), nil, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var resp memory.ContextResponse
					if json.Unmarshal(body, &resp) == nil {
						writeOut(resp.Markdown)
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		resp, ok := svc.Context(project, maxChars)
		if !ok {
			return writeErr("Vault directory not found", 1)
		}
		if wantsJSON {
			writeJSONVal(resp)
		} else {
			writeOut(resp.Markdown)
		}
		return 0

	case "search":
		query := strings.Join(opts.positionals, " ")
		layer := strings.TrimSpace(opts.values["layer"])
		noteType := strings.TrimSpace(opts.values["type"])
		tag := strings.TrimSpace(opts.values["tag"])
		smart := strings.TrimSpace(opts.values["smart"])
		limit := 20
		if n, err := strconv.Atoi(strings.TrimSpace(opts.values["limit"])); err == nil && n > 0 {
			limit = n
		}
		hops := 0
		if opts.flags["multi-hop"] {
			hops = 2
		}
		if rawHops := strings.TrimSpace(opts.values["hops"]); rawHops != "" {
			if n, err := strconv.Atoi(rawHops); err == nil && n > 0 {
				if n >= 2 {
					hops = 2
				} else {
					hops = 1
				}
			}
		}
		mode := strings.TrimSpace(opts.values["mode"])
		if mode == "" && opts.flags["passages"] {
			mode = "passages"
		}
		rerank := ""
		if opts.flags["rerank"] {
			rerank = "auto"
		} else if rawRerank := strings.TrimSpace(opts.values["rerank"]); rawRerank != "" {
			rerank = rawRerank
		}
		var reviewed *bool
		switch strings.ToLower(strings.TrimSpace(opts.values["reviewed"])) {
		case "true", "1", "yes":
			b := true
			reviewed = &b
		case "false", "0", "no":
			b := false
			reviewed = &b
		}
		if allowGateway {
			q := url.Values{}
			q.Set("q", query)
			q.Set("limit", strconv.Itoa(limit))
			if hops > 0 {
				q.Set("hops", strconv.Itoa(hops))
			}
			if mode != "" {
				q.Set("mode", mode)
			}
			if rerank != "" {
				q.Set("rerank", rerank)
			}
			if layer != "" {
				q.Set("layer", layer)
			}
			if noteType != "" {
				q.Set("type", noteType)
			}
			if tag != "" {
				q.Set("tag", tag)
			}
			if smart != "" {
				q.Set("smart", smart)
			}
			if reviewed != nil {
				q.Set("reviewed", strconv.FormatBool(*reviewed))
			}
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/search?"+q.Encode(), nil, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var resp memory.SearchResponse
					if json.Unmarshal(body, &resp) == nil {
						writeOut(formatMemorySearchText(resp))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		resp := svc.Search(memory.SearchFilter{
			Query: query, Layer: layer, NoteType: noteType, Tag: tag, Reviewed: reviewed, Smart: smart, Limit: limit,
			Hops: hops, Mode: mode, Rerank: rerank,
		})
		if wantsJSON {
			writeJSONVal(resp)
		} else {
			writeOut(formatMemorySearchText(resp))
		}
		return 0

	case "get":
		if len(opts.positionals) == 0 || strings.TrimSpace(opts.positionals[0]) == "" {
			return writeErr("Usage: prism-memory get <path_or_alias> [--max-chars N] [--json]", 2)
		}
		ref := strings.TrimSpace(opts.positionals[0])
		maxChars := 20000
		if raw := firstNonEmpty(opts.values["max-chars"], opts.values["max_chars"]); raw != "" {
			if n, err := strconv.Atoi(raw); err == nil && n > 0 {
				maxChars = n
			}
		}
		if allowGateway {
			q := url.Values{}
			q.Set("ref", ref)
			q.Set("max_chars", strconv.Itoa(maxChars))
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/get?"+q.Encode(), nil, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var note memory.NoteRecord
					if json.Unmarshal(body, &note) == nil {
						writeOut(fmt.Sprintf("# %s (%s)\n\n%s", note.Title, note.Path, note.Body))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		note, ok := svc.GetNote(ref, maxChars)
		if !ok || note == nil {
			return writeErr("Note not found: "+ref, 1)
		}
		if wantsJSON {
			writeJSONVal(note)
		} else {
			writeOut(fmt.Sprintf("# %s (%s)\n\n%s", note.Title, note.Path, note.Body))
		}
		return 0

	case "links":
		if len(opts.positionals) == 0 || strings.TrimSpace(opts.positionals[0]) == "" {
			return writeErr("Usage: prism-memory links <path_or_alias> [--json]", 2)
		}
		ref := strings.TrimSpace(opts.positionals[0])
		if allowGateway {
			q := url.Values{}
			q.Set("ref", ref)
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/links?"+q.Encode(), nil, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var resp memory.LinksResponse
					if json.Unmarshal(body, &resp) == nil {
						writeOut(formatMemoryLinksText(&resp))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		resp, ok := svc.GetLinks(ref)
		if !ok || resp == nil {
			return writeErr("Note not found: "+ref, 1)
		}
		if wantsJSON {
			writeJSONVal(resp)
		} else {
			writeOut(formatMemoryLinksText(resp))
		}
		return 0

	case "propose":
		var tags []string
		for _, t := range strings.Split(opts.values["tags"], ",") {
			if c := strings.TrimSpace(t); c != "" {
				tags = append(tags, c)
			}
		}
		title := strings.TrimSpace(opts.values["title"])
		if title == "" && len(opts.positionals) > 0 {
			title = strings.TrimSpace(opts.positionals[0])
		}
		content := strings.TrimSpace(opts.values["content"])
		if content == "" && len(opts.positionals) > 1 {
			content = strings.TrimSpace(opts.positionals[1])
		}
		req := memory.ProposeRequest{
			Kind:            firstNonEmpty(opts.values["kind"], memory.ProposalFact),
			Title:           title,
			Content:         content,
			Why:             strings.TrimSpace(opts.values["why"]),
			Project:         strings.TrimSpace(opts.values["project"]),
			TargetPath:      strings.TrimSpace(firstNonEmpty(opts.values["target"], opts.values["target-path"])),
			SessionGlobalID: strings.TrimSpace(firstNonEmpty(opts.values["session"], opts.values["session-id"])),
			Tags:            tags,
		}
		if req.Title == "" || req.Content == "" {
			return writeErr("Usage: prism-memory propose --kind <kind> --title <title> --content <content> [--why ...] [--project ...] [--target ...] [--session ...] [--tags a,b] [--json]", 2)
		}
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, "/v1/memory/propose", req, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var it memory.InboxItem
					if json.Unmarshal(body, &it) == nil {
						writeOut(fmt.Sprintf("Staged proposal %s [%s]: %s", it.ID, it.Kind, it.Title))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		it, err := svc.Propose(req)
		if err != nil {
			return writeErr(err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(it)
		} else {
			writeOut(fmt.Sprintf("Staged proposal %s [%s]: %s", it.ID, it.Kind, it.Title))
		}
		return 0

	case "inbox":
		sub := "list"
		subArgs := tail
		if len(tail) > 0 && !strings.HasPrefix(tail[0], "-") {
			sub = strings.ToLower(strings.TrimSpace(tail[0]))
			subArgs = tail[1:]
		}
		sopts := parseFlexibleMemoryOptions(subArgs)
		switch sub {
		case "list", "ls":
			st := firstNonEmpty(sopts.values["status"], memory.InboxPending)
			limit := 100
			if n, err := strconv.Atoi(strings.TrimSpace(sopts.values["limit"])); err == nil && n > 0 {
				limit = n
			}
			if allowGateway {
				q := url.Values{}
				q.Set("status", st)
				q.Set("limit", strconv.Itoa(limit))
				if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/inbox?"+q.Encode(), nil, 10*time.Second); ok {
					if status < 200 || status >= 300 {
						return handleGWError(status, body)
					}
					if wantsJSON {
						writeOut(strings.TrimSpace(string(body)))
					} else {
						var wrap struct {
							Items []memory.InboxItem `json:"items"`
						}
						if json.Unmarshal(body, &wrap) == nil {
							writeOut(formatInboxText(wrap.Items))
						} else {
							writeOut(strings.TrimSpace(string(body)))
						}
					}
					return 0
				}
			}
			svc, cleanup := openFallback()
			if svc == nil {
				return writeErr("Unable to open memory store", 1)
			}
			defer cleanup()
			items := svc.ListInbox(st, limit)
			if wantsJSON {
				writeJSONVal(map[string]any{"ok": true, "items": items})
			} else {
				writeOut(formatInboxText(items))
			}
			return 0

		case "update":
			id := strings.TrimSpace(sopts.values["id"])
			if id == "" && len(sopts.positionals) > 0 {
				id = strings.TrimSpace(sopts.positionals[0])
			}
			if id == "" {
				return writeErr("Usage: prism-memory inbox update <id> [--kind ...] [--title ...] [--content ...] [--why ...] [--project ...] [--target ...] [--json]", 2)
			}
			req := memory.InboxUpdateRequest{ID: id}
			if v, ok := sopts.values["kind"]; ok {
				req.Kind = &v
			}
			if v, ok := sopts.values["title"]; ok {
				req.Title = &v
			}
			if v, ok := sopts.values["content"]; ok {
				req.Content = &v
			}
			if v, ok := sopts.values["why"]; ok {
				req.Why = &v
			}
			if v, ok := sopts.values["project"]; ok {
				req.Project = &v
			}
			if v, ok := sopts.values["target"]; ok {
				req.TargetPath = &v
			} else if v, ok := sopts.values["target-path"]; ok {
				req.TargetPath = &v
			}
			if allowGateway {
				if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, "/v1/memory/inbox/update", req, 10*time.Second); ok {
					if status < 200 || status >= 300 {
						return handleGWError(status, body)
					}
					if wantsJSON {
						writeOut(strings.TrimSpace(string(body)))
					} else {
						if it, ok := decodeInboxItemCompat(body); ok && it.ID != "" {
							writeOut("Updated inbox item " + it.ID + ": " + it.Title)
						} else {
							writeOut("Updated inbox item " + id)
						}
					}
					return 0
				}
			}
			svc, cleanup := openFallback()
			if svc == nil {
				return writeErr("Unable to open memory store", 1)
			}
			defer cleanup()
			it, err := svc.UpdateInboxItem(req)
			if err != nil {
				return writeErr(err.Error(), 1)
			}
			if wantsJSON {
				writeJSONVal(it)
			} else {
				writeOut("Updated inbox item " + it.ID)
			}
			return 0

		case "status", "apply", "discard":
			id := strings.TrimSpace(sopts.values["id"])
			if id == "" && len(sopts.positionals) > 0 {
				id = strings.TrimSpace(sopts.positionals[0])
			}
			st := sub
			if sub == "apply" {
				st = memory.InboxApplied
			} else if sub == "discard" {
				st = memory.InboxDiscarded
			} else {
				st = strings.TrimSpace(sopts.values["status"])
				if st == "" && len(sopts.positionals) > 1 {
					st = strings.TrimSpace(sopts.positionals[1])
				}
			}
			if id == "" || st == "" {
				return writeErr("Usage: prism-memory inbox status <id> <pending|applied|discarded> [--json]", 2)
			}
			req := memory.InboxStatusRequest{ID: id, Status: st}
			if allowGateway {
				if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, "/v1/memory/inbox/status", req, 10*time.Second); ok {
					if status < 200 || status >= 300 {
						return handleGWError(status, body)
					}
					if wantsJSON {
						writeOut(strings.TrimSpace(string(body)))
					} else {
						writeOut(fmt.Sprintf("Updated %s -> %s", id, st))
					}
					return 0
				}
			}
			svc, cleanup := openFallback()
			if svc == nil {
				return writeErr("Unable to open memory store", 1)
			}
			defer cleanup()
			if !svc.UpdateInboxStatus(id, st) {
				return writeErr("Failed to update inbox status", 1)
			}
			if wantsJSON {
				writeJSONVal(map[string]any{"ok": true, "id": id, "status": st})
			} else {
				writeOut(fmt.Sprintf("Updated %s -> %s", id, st))
			}
			return 0

		case "delete", "rm":
			id := strings.TrimSpace(sopts.values["id"])
			if id == "" && len(sopts.positionals) > 0 {
				id = strings.TrimSpace(sopts.positionals[0])
			}
			if id == "" {
				return writeErr("Usage: prism-memory inbox delete <id> [--json]", 2)
			}
			svc, cleanup := openFallback()
			if svc == nil {
				return writeErr("Unable to open memory store", 1)
			}
			defer cleanup()
			if !svc.DeleteInboxItem(id) {
				return writeErr("Inbox item not found: "+id, 1)
			}
			if wantsJSON {
				writeJSONVal(map[string]any{"ok": true, "id": id})
			} else {
				writeOut("Deleted inbox item " + id)
			}
			return 0

		case "mark-applied":
			if allowGateway {
				if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, "/v1/memory/inbox/mark-applied", nil, 10*time.Second); ok {
					if status < 200 || status >= 300 {
						return handleGWError(status, body)
					}
					writeOut(strings.TrimSpace(string(body)))
					return 0
				}
			}
			svc, cleanup := openFallback()
			if svc == nil {
				return writeErr("Unable to open memory store", 1)
			}
			defer cleanup()
			c := svc.MarkPendingInboxApplied()
			if wantsJSON {
				writeJSONVal(map[string]any{"ok": true, "count": c})
			} else {
				writeOut(fmt.Sprintf("Marked %d pending inbox item(s) applied.", c))
			}
			return 0

		default:
			return writeErr("Unknown inbox subcommand: "+sub, 2)
		}

	case "lint":
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/lint", nil, 15*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var rep memory.LintReport
					if json.Unmarshal(body, &rep) == nil {
						writeOut(formatLintText(rep))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		rep, ok := svc.Lint()
		if !ok {
			return writeErr("Vault directory not found", 1)
		}
		if wantsJSON {
			writeJSONVal(rep)
		} else {
			writeOut(formatLintText(rep))
		}
		return 0

	case "prepare-daily":
		var since *int64
		var days *int
		targetDate := strings.TrimSpace(firstNonEmpty(opts.values["date"], opts.values["target-date"]))
		limit := 50
		if v, err := strconv.ParseInt(strings.TrimSpace(opts.values["since"]), 10, 64); err == nil {
			since = &v
		}
		if v, err := strconv.Atoi(strings.TrimSpace(opts.values["days"])); err == nil && v > 0 {
			days = &v
		}
		if v, err := strconv.Atoi(strings.TrimSpace(opts.values["limit"])); err == nil && v > 0 {
			limit = v
		}
		if allowGateway {
			q := url.Values{}
			if since != nil {
				q.Set("since_cursor_ms", strconv.FormatInt(*since, 10))
			}
			if days != nil {
				q.Set("days", strconv.Itoa(*days))
			}
			if targetDate != "" {
				q.Set("date", targetDate)
			}
			if limit > 0 {
				q.Set("limit", strconv.Itoa(limit))
			}
			target := "/v1/memory/prepare-daily"
			if enc := q.Encode(); enc != "" {
				target += "?" + enc
			}
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, target, nil, 30*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var b memory.DailyBundle
					if json.Unmarshal(body, &b) == nil {
						writeOut(b.MarkdownBrief)
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		b, err := svc.PrepareDailyWithOptions(memory.DailyBundleOptions{
			SinceCursorMs: since,
			Days:          days,
			TargetDate:    targetDate,
			Limit:         limit,
		})
		if err != nil {
			return writeErr(err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(b)
		} else {
			writeOut(b.MarkdownBrief)
		}
		return 0

	case "prepare-weekly":
		days := 7
		if v, err := strconv.Atoi(strings.TrimSpace(opts.values["days"])); err == nil && v > 0 {
			days = v
		}
		targetWeek := strings.TrimSpace(firstNonEmpty(opts.values["week"], opts.values["target-week"]))
		if allowGateway {
			q := url.Values{}
			q.Set("days", strconv.Itoa(days))
			if targetWeek != "" {
				q.Set("week", targetWeek)
			}
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/prepare-weekly?"+q.Encode(), nil, 30*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var b memory.WeeklyBundle
					if json.Unmarshal(body, &b) == nil {
						writeOut(b.MarkdownBrief)
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		b, err := svc.PrepareWeeklyWithOptions(memory.WeeklyBundleOptions{
			Days:       days,
			TargetWeek: targetWeek,
		})
		if err != nil {
			return writeErr(err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(b)
		} else {
			writeOut(b.MarkdownBrief)
		}
		return 0

	case "verify-vault", "verify":
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/verify", nil, 20*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				var rep memory.VerifyReport
				_ = json.Unmarshal(body, &rep)
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					writeOut(formatVerifyText(rep))
				}
				if !rep.Passed {
					return 1
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		rep, ok := svc.Verify()
		if !ok {
			return writeErr("Vault directory not found", 1)
		}
		if wantsJSON {
			writeJSONVal(rep)
		} else {
			writeOut(formatVerifyText(rep))
		}
		if !rep.Passed {
			return 1
		}
		return 0

	case "diff":
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/diff", nil, 20*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var rep memory.DiffReport
					if json.Unmarshal(body, &rep) == nil {
						writeOut(formatDiffText(rep))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		rep, ok := svc.Diff()
		if !ok {
			return writeErr("Vault directory not found", 1)
		}
		if wantsJSON {
			writeJSONVal(rep)
		} else {
			writeOut(formatDiffText(rep))
		}
		return 0

	case "commit-daily":
		var cursor int64
		if v, err := strconv.ParseInt(strings.TrimSpace(opts.values["cursor"]), 10, 64); err == nil {
			cursor = v
		}
		req := memory.CommitRequest{
			Message:          strings.TrimSpace(opts.values["message"]),
			Push:             opts.flags["push"],
			MarkInboxApplied: opts.flags["mark-inbox-applied"] || opts.flags["mark_inbox_applied"],
			CursorMs:         cursor,
			Weekly:           opts.flags["weekly"],
		}
		if allowGateway {
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodPost, "/v1/memory/commit-daily", req, 60*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var resp memory.CommitResponse
					if json.Unmarshal(body, &resp) == nil {
						writeOut(firstNonEmpty(resp.Summary, resp.Output, "Committed daily distillation."))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		resp, err := svc.CommitDaily(req)
		if err != nil {
			return writeErr(err.Error(), 1)
		}
		if wantsJSON {
			writeJSONVal(resp)
		} else {
			writeOut(firstNonEmpty(resp.Summary, resp.Output))
		}
		return 0

	case "runs":
		limit := 20
		if n, err := strconv.Atoi(strings.TrimSpace(opts.values["limit"])); err == nil && n > 0 {
			limit = n
		}
		if allowGateway {
			q := url.Values{}
			q.Set("limit", strconv.Itoa(limit))
			if status, body, ok := requestLoopbackGatewayJSON(gwPort, http.MethodGet, "/v1/memory/runs?"+q.Encode(), nil, 10*time.Second); ok {
				if status < 200 || status >= 300 {
					return handleGWError(status, body)
				}
				if wantsJSON {
					writeOut(strings.TrimSpace(string(body)))
				} else {
					var wrap memory.RunsResponse
					if json.Unmarshal(body, &wrap) == nil {
						writeOut(formatRunsText(wrap.Runs))
					} else {
						writeOut(strings.TrimSpace(string(body)))
					}
				}
				return 0
			}
		}
		svc, cleanup := openFallback()
		if svc == nil {
			return writeErr("Unable to open memory store", 1)
		}
		defer cleanup()
		runs := svc.Runs(limit)
		if wantsJSON {
			writeJSONVal(memory.RunsResponse{OK: true, Runs: runs})
		} else {
			writeOut(formatRunsText(runs))
		}
		return 0

	default:
		return writeErr(fmt.Sprintf("Unknown command: %s. Run 'prism-memory help'.", cmd), 2)
	}
}

func normalizeVaultComparePath(p string) string {
	clean := filepath.Clean(strings.TrimSpace(p))
	if abs, err := filepath.Abs(clean); err == nil {
		clean = abs
	}
	if resolved, err := filepath.EvalSymlinks(clean); err == nil {
		clean = resolved
	}
	return filepath.Clean(clean)
}

func decodeInboxItemCompat(body []byte) (memory.InboxItem, bool) {
	var wrap struct {
		Item *memory.InboxItem `json:"item"`
	}
	if json.Unmarshal(body, &wrap) == nil && wrap.Item != nil && wrap.Item.ID != "" {
		return *wrap.Item, true
	}
	var item memory.InboxItem
	if json.Unmarshal(body, &item) == nil && item.ID != "" {
		return item, true
	}
	return memory.InboxItem{}, false
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func memoryCLIHelpText() string {
	return `prism-memory — PrismNode AI Memory & LLM Wiki CLI

Usage:
  prism-memory status [--json]
  prism-memory reindex [--full] [--json]
  prism-memory context [--project name] [--max-chars N] [--json]
  prism-memory search [query] [--layer wiki|memory|learning|raw|templates|root] [--type T] [--tag T] [--reviewed true|false] [--smart unreviewed|low_confidence|from_session|updated_7d] [--limit N] [--hops 1|2] [--multi-hop] [--mode notes|passages|hybrid] [--passages] [--rerank] [--json]
  prism-memory get <path_or_alias> [--max-chars N] [--json]
  prism-memory links <path_or_alias> [--json]
  prism-memory propose --kind fact|decision|troubleshooting|idea|concept|entity --title <title> --content <content> [--why ...] [--project ...] [--target ...] [--session ...] [--tags a,b] [--json]
  prism-memory inbox list [--status pending|applied|discarded|all] [--limit N] [--json]
  prism-memory inbox update <id> [--kind ...] [--title ...] [--content ...] [--why ...] [--project ...] [--target ...] [--json]
  prism-memory inbox status <id> <pending|applied|discarded> [--json]
  prism-memory inbox delete <id> [--json]
  prism-memory inbox mark-applied [--json]
  prism-memory lint [--json]
  prism-memory prepare-daily [--since ms|--days N|--date YYYY-MM-DD] [--limit N] [--json]
  prism-memory prepare-weekly [--days N|--week YYYY-Www] [--json]
  prism-memory verify-vault [--json]
  prism-memory diff [--json]
  prism-memory commit-daily [--message msg] [--push] [--mark-inbox-applied] [--cursor ms] [--weekly] [--json]
  prism-memory runs [--limit N] [--json]
  prism-memory install-cli [--json]
  prism-memory install-skill [--source owner/repo] [--skill NAME] [--custom PATH] [--json]`
}

func formatMemoryStatusText(st memory.StatusSummary) string {
	lines := []string{
		fmt.Sprintf("PrismNode AI Memory (%s, enabled=%v)", st.VaultPath, st.Enabled),
		fmt.Sprintf("Notes: %d | Inbox pending: %d | Undistilled sessions: %d", st.TotalNotes, st.PendingInboxCount, st.UndistilledSessionCount),
		fmt.Sprintf("Lint: %s (%d issue(s)) | hot.md: %d/%d | Git dirty: %d", st.LintHealth, st.LintIssueCount, st.HotLineCount, st.HotMaxLines, st.GitDirtyCount),
	}
	return strings.Join(lines, "\n")
}

func formatMemorySearchText(resp memory.SearchResponse) string {
	var header []string
	if len(resp.ActivatedTerms) > 0 {
		header = append(header, fmt.Sprintf("Activated terms: %s", strings.Join(resp.ActivatedTerms, ", ")))
	}
	if resp.Mode == "passages" && len(resp.Passages) > 0 {
		lines := append([]string{}, header...)
		for _, p := range resp.Passages {
			loc := fmt.Sprintf("L%d-L%d", p.StartLine, p.EndLine)
			if p.HeadingPath != "" {
				loc = fmt.Sprintf("%s · %s", p.HeadingPath, loc)
			}
			hopBadge := ""
			if p.Hop >= 2 {
				hopBadge = " [hop=2"
				if len(p.ViaTerms) > 0 {
					hopBadge += " via " + strings.Join(p.ViaTerms, ", ")
				}
				hopBadge += "]"
			}
			lines = append(lines, fmt.Sprintf("%s [%s]%s (%.3f)\n  %s", p.Path, loc, hopBadge, p.Score, p.Snippet))
		}
		return strings.Join(lines, "\n")
	}
	if len(resp.Items) == 0 {
		return "No matching notes."
	}
	lines := append([]string{}, header...)
	for _, it := range resp.Items {
		hopBadge := ""
		if len(it.MatchedChunks) > 0 && it.MatchedChunks[0].Hop >= 2 {
			hopBadge = " [hop=2"
			if len(it.MatchedChunks[0].ViaTerms) > 0 {
				hopBadge += " via " + strings.Join(it.MatchedChunks[0].ViaTerms, ", ")
			}
			hopBadge += "]"
		}
		lines = append(lines, fmt.Sprintf("[%s] %s (%s)%s\n  %s", it.Layer, it.Title, it.Path, hopBadge, it.Snippet))
	}
	return strings.Join(lines, "\n")
}

func formatMemoryLinksText(resp *memory.LinksResponse) string {
	lines := []string{fmt.Sprintf("%s (%s)", resp.Title, resp.Path)}
	lines = append(lines, fmt.Sprintf("  Outgoing: %d | Incoming: %d | Broken: %d", len(resp.Outgoing), len(resp.Incoming), len(resp.Broken)))
	for _, l := range resp.Broken {
		lines = append(lines, fmt.Sprintf("  [BROKEN] [[%s]]", l.Target))
	}
	return strings.Join(lines, "\n")
}

func formatInboxText(items []memory.InboxItem) string {
	if len(items) == 0 {
		return "Inbox is empty."
	}
	lines := make([]string, 0, len(items))
	for _, it := range items {
		lines = append(lines, fmt.Sprintf("[%s/%s] %s (id=%s)", it.Status, it.Kind, it.Title, it.ID))
	}
	return strings.Join(lines, "\n")
}

func formatLintText(rep memory.LintReport) string {
	lines := []string{fmt.Sprintf("Lint health: %s (%d issue(s), %d notes, hot.md %d/%d)", rep.HealthLevel, len(rep.Issues), rep.NoteCount, rep.HotLineCount, rep.HotMaxLines)}
	for _, iss := range rep.Issues {
		lines = append(lines, fmt.Sprintf("  [%s] %s — %s", iss.Severity, iss.Path, iss.Message))
	}
	return strings.Join(lines, "\n")
}

func formatVerifyText(rep memory.VerifyReport) string {
	if rep.Passed {
		return fmt.Sprintf("PASS: 5/5 guardrails passed (hot.md %d/%d, %d changed file(s))", rep.HotLineCount, rep.HotMaxLines, len(rep.ChangedFiles))
	}
	lines := []string{fmt.Sprintf("FAIL: %d violation(s)", len(rep.Violations))}
	for _, v := range rep.Violations {
		lines = append(lines, fmt.Sprintf("  [%s] %s: %s", v.Rule, v.Path, v.Message))
	}
	return strings.Join(lines, "\n")
}

func formatDiffText(rep memory.DiffReport) string {
	if !rep.IsGitRepo {
		return "Vault is not a git repository."
	}
	if len(rep.ChangedFiles) == 0 {
		return fmt.Sprintf("Clean working tree on %s.", rep.Branch)
	}
	return strings.TrimSpace(rep.StatusShort) + "\n\n" + rep.UnifiedDiff
}

func formatRunsText(runs []memory.RunRecord) string {
	if len(runs) == 0 {
		return "No distillation runs recorded."
	}
	lines := make([]string, 0, len(runs))
	for _, r := range runs {
		st := "FAIL"
		if r.Succeeded {
			st = "OK"
		}
		lines = append(lines, fmt.Sprintf("[%s] %s %s (%s) %.1fs files=%d commit=%s", st, r.ID, r.Kind, r.Runner, r.DurationSec, r.ChangedFileCount, r.CommitHash))
	}
	return strings.Join(lines, "\n")
}
