// SPDX-License-Identifier: MIT
package main

import (
	"encoding/json"
	"net/http"
	"strconv"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

type distillStartIPCRequest struct {
	memory.DistillStartOptions
	Weekly bool `json:"weekly"`
}

func (r distillStartIPCRequest) toOptions() memory.DistillStartOptions {
	opts := r.DistillStartOptions
	if opts.Kind == "" {
		if r.Weekly {
			opts.Kind = memory.TaskWeekly
		} else {
			opts.Kind = memory.TaskDaily
		}
	}
	return opts
}

func (s *uiIPCServer) registerMemoryRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/ui/memory/status", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryStatus())
	}))
	mux.HandleFunc("/ui/memory/reindex", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryReindex()
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/context", s.auth(func(w http.ResponseWriter, r *http.Request) {
		maxChars, _ := strconv.Atoi(r.URL.Query().Get("max_chars"))
		if maxChars <= 0 {
			maxChars = 6000
		}
		res, err := s.app.MemoryContext(r.URL.Query().Get("project"), maxChars)
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/search", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var f memory.SearchFilter
		_ = json.NewDecoder(r.Body).Decode(&f)
		res, err := s.app.MemorySearch(f)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/search/unified", s.auth(func(w http.ResponseWriter, r *http.Request) {
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		if limit <= 0 {
			limit = 12
		}
		res, err := s.app.MemorySearchUnified(r.URL.Query().Get("q"), limit)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/note", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryGetNote(r.URL.Query().Get("path"))
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/links", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryGetLinks(r.URL.Query().Get("path"))
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/inbox", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodDelete {
			id := strings.TrimSpace(r.URL.Query().Get("id"))
			if id == "" {
				var body struct {
					ID string `json:"id"`
				}
				_ = json.NewDecoder(r.Body).Decode(&body)
				id = strings.TrimSpace(body.ID)
			}
			if id == "" {
				http.Error(w, "missing id", http.StatusBadRequest)
				return
			}
			if !s.app.MemoryDeleteInboxItem(id) {
				http.Error(w, "inbox item not found", http.StatusNotFound)
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"ok": true})
			return
		}
		items, err := s.app.MemoryListInbox(r.URL.Query().Get("status"))
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, items)
	}))
	mux.HandleFunc("/ui/memory/inbox/delete", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			ID string `json:"id"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		id := strings.TrimSpace(body.ID)
		if id == "" {
			http.Error(w, "missing id", http.StatusBadRequest)
			return
		}
		if !s.app.MemoryDeleteInboxItem(id) {
			http.Error(w, "inbox item not found", http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/propose", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var req memory.ProposeRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		it, err := s.app.MemoryPropose(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, it)
	}))
	mux.HandleFunc("/ui/memory/inbox/update", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var req memory.InboxUpdateRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		it, err := s.app.MemoryUpdateInbox(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, it)
	}))
	mux.HandleFunc("/ui/memory/inbox/status", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var req memory.InboxStatusRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if err := s.app.MemoryUpdateInboxStatus(req.ID, req.Status); err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/lint", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryLint()
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/diff", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryDiff()
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/verify", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemoryVerify()
		if err != nil {
			http.Error(w, err.Error(), http.StatusNotFound)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/commit", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var req memory.CommitRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		res, err := s.app.MemoryCommit(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/discard", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryDiscardChanges(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/runs", s.auth(func(w http.ResponseWriter, r *http.Request) {
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		if limit <= 0 {
			limit = 20
		}
		runs, err := s.app.MemoryListRuns(limit)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, runs)
	}))
	mux.HandleFunc("/ui/memory/activity", s.auth(func(w http.ResponseWriter, r *http.Request) {
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		if limit <= 0 {
			limit = 10
		}
		writeJSON(w, http.StatusOK, s.app.MemoryRecentActivity(limit))
	}))
	mux.HandleFunc("/ui/memory/session-links", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemorySessionLinks())
	}))
	mux.HandleFunc("/ui/memory/calendar", s.auth(func(w http.ResponseWriter, r *http.Request) {
		year, _ := strconv.Atoi(r.URL.Query().Get("year"))
		month, _ := strconv.Atoi(r.URL.Query().Get("month"))
		res, err := s.app.MemoryCalendarMonth(year, month)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/calendar/day", s.auth(func(w http.ResponseWriter, r *http.Request) {
		dateKey := strings.TrimSpace(r.URL.Query().Get("date"))
		res, err := s.app.MemoryCalendarDayEntries(dateKey)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/backlog", s.auth(func(w http.ResponseWriter, r *http.Request) {
		days, _ := strconv.Atoi(r.URL.Query().Get("days"))
		if days <= 0 {
			days = 14
		}
		res, err := s.app.MemoryRecentBacklogDays(days)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/weekly-summaries", s.auth(func(w http.ResponseWriter, r *http.Request) {
		weeks, _ := strconv.Atoi(r.URL.Query().Get("weeks"))
		if weeks <= 0 {
			weeks = 12
		}
		res, err := s.app.MemoryWeeklySummaries(weeks)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/backfill/start", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var opts memory.BackfillStartOptions
		if err := json.NewDecoder(r.Body).Decode(&opts); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if err := s.app.MemoryStartBackfill(opts); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/backfill/cancel", s.auth(func(w http.ResponseWriter, r *http.Request) {
		s.app.MemoryCancelBackfill()
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/backfill/resume", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryResumeBackfill(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/backfill/clear", s.auth(func(w http.ResponseWriter, r *http.Request) {
		s.app.MemoryClearBackfill()
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/backfill/select-log", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Key     string `json:"key"`
			DateKey string `json:"date_key"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		key := strings.TrimSpace(body.Key)
		if key == "" {
			key = strings.TrimSpace(body.DateKey)
		}
		s.app.MemorySelectBackfillLogDate(key)
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/backfill/status", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryBackfillSnapshot())
	}))
	mux.HandleFunc("/ui/memory/distill/start", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body distillStartIPCRequest
		_ = json.NewDecoder(r.Body).Decode(&body)
		opts := body.toOptions()
		var err error
		if opts.TargetDate == "" && opts.TargetWeek == "" && opts.SinceCursorMs == nil && opts.Days == nil && opts.Limit == 0 && opts.AutoCommit == nil && opts.Push == nil && opts.TaskHint == "" && !opts.IncludeAlreadyDistilled {
			err = s.app.MemoryStartDistill(opts.Kind == memory.TaskWeekly)
		} else {
			err = s.app.MemoryStartDistillWithOptions(opts)
		}
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/distill/stop", s.auth(func(w http.ResponseWriter, r *http.Request) {
		s.app.MemoryStopDistill()
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/distill/snapshot", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryDistillSnapshot())
	}))
	mux.HandleFunc("/ui/memory/distill/prompt", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var req distillStartIPCRequest
		if r.Method == http.MethodPost {
			_ = json.NewDecoder(r.Body).Decode(&req)
		} else {
			q := r.URL.Query()
			req.Weekly = q.Get("weekly") == "1" || strings.EqualFold(q.Get("weekly"), "true")
			req.TargetDate = strings.TrimSpace(q.Get("target_date"))
			req.TargetWeek = strings.TrimSpace(q.Get("target_week"))
			req.IncludeAlreadyDistilled = q.Get("include_already_distilled") == "1" || strings.EqualFold(q.Get("include_already_distilled"), "true")
		}
		opts := req.toOptions()
		if opts.TargetDate == "" && opts.TargetWeek == "" && !opts.IncludeAlreadyDistilled {
			writeJSON(w, http.StatusOK, map[string]string{"prompt": s.app.MemoryCopyablePrompt(opts.Kind == memory.TaskWeekly)})
			return
		}
		prompt, err := s.app.MemoryCopyablePromptForTarget(opts)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"prompt": prompt})
	}))
	mux.HandleFunc("/ui/memory/fix/broken-links", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Issues []memory.LintIssue `json:"issues"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		if err := s.app.MemoryStartFixBrokenLinks(body.Issues); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/fix/guardrails", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryStartFixGuardrails(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/fix/lint", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Category memory.LintFixCategory `json:"category"`
			Issues   []memory.LintIssue     `json:"issues"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if err := s.app.MemoryStartFixLintIssues(body.Category, body.Issues); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/fix/all", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryStartFixAllHealthIssues(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/fix/errors", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryStartFixHealthErrors(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/runner/catalog", s.auth(func(w http.ResponseWriter, r *http.Request) {
		force := r.URL.Query().Get("force") == "1" || strings.EqualFold(r.URL.Query().Get("force"), "true")
		writeJSON(w, http.StatusOK, s.app.MemoryRunnerCatalog(force))
	}))
	mux.HandleFunc("/ui/memory/runner/catalog/cached", s.auth(func(w http.ResponseWriter, r *http.Request) {
		cat, ok := s.app.MemoryCachedRunnerCatalog()
		writeJSON(w, http.StatusOK, map[string]any{"ok": ok, "catalog": cat})
	}))
	mux.HandleFunc("/ui/memory/runner/thinking-options", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryActiveThinkingOptions())
	}))
	mux.HandleFunc("/ui/memory/runner/test-acp", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryTestACP())
	}))
	mux.HandleFunc("/ui/memory/runner/test-acp/last", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryLastACPTestResult())
	}))
	mux.HandleFunc("/ui/memory/tools", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryToolStatus())
	}))
	mux.HandleFunc("/ui/memory/tools/install", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.MemoryInstallAllTools(); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/ui/memory/wiki-skill/status", s.auth(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, s.app.MemoryWikiSkillStatus())
	}))
	mux.HandleFunc("/ui/memory/wiki-skill/sync", s.auth(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.app.MemorySyncWikiSkill()
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/wiki-skill/discover", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Source string `json:"source"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		res, err := s.app.MemoryDiscoverRepoSkills(body.Source)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/memory/wiki-skill/import", s.auth(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Path string `json:"path"`
			Name string `json:"name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		res, err := s.app.MemoryImportCustomWikiSkill(body.Path, body.Name)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, http.StatusOK, res)
	}))
	mux.HandleFunc("/ui/core/restart", s.auth(func(w http.ResponseWriter, r *http.Request) {
		if err := s.app.RestartCoreServices(); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
}

// MARK: - RemoteNodeClient AI Memory Methods

func (c *RemoteNodeClient) MemoryStatus() memory.StatusSummary {
	var out memory.StatusSummary
	_ = c.doJSON(http.MethodGet, "/ui/memory/status", nil, &out)
	return out
}

func (c *RemoteNodeClient) MemoryReindex() (*memory.ReindexResult, error) {
	var out memory.ReindexResult
	if err := c.doJSON(http.MethodPost, "/ui/memory/reindex", nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryContext(project string, maxChars int) (*memory.ContextResponse, error) {
	var out memory.ContextResponse
	path := "/ui/memory/context?max_chars=" + strconv.Itoa(maxChars) + "&project=" + urlQueryEscape(project)
	if err := c.doJSON(http.MethodGet, path, nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemorySearch(filter memory.SearchFilter) (*memory.SearchResponse, error) {
	var out memory.SearchResponse
	if err := c.doJSON(http.MethodPost, "/ui/memory/search", filter, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryGetNote(relPath string) (*memory.NoteRecord, error) {
	var out memory.NoteRecord
	if err := c.doJSON(http.MethodGet, "/ui/memory/note?path="+urlQueryEscape(relPath), nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryGetLinks(relPath string) (*memory.LinksResponse, error) {
	var out memory.LinksResponse
	if err := c.doJSON(http.MethodGet, "/ui/memory/links?path="+urlQueryEscape(relPath), nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryListInbox(status string) ([]memory.InboxItem, error) {
	var out []memory.InboxItem
	if err := c.doJSON(http.MethodGet, "/ui/memory/inbox?status="+urlQueryEscape(status), nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryPropose(req memory.ProposeRequest) (*memory.InboxItem, error) {
	var out memory.InboxItem
	if err := c.doJSON(http.MethodPost, "/ui/memory/propose", req, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryUpdateInbox(req memory.InboxUpdateRequest) (*memory.InboxItem, error) {
	var out memory.InboxItem
	if err := c.doJSON(http.MethodPost, "/ui/memory/inbox/update", req, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryUpdateInboxStatus(id, status string) error {
	return c.doJSON(http.MethodPost, "/ui/memory/inbox/status", memory.InboxStatusRequest{ID: id, Status: status}, nil)
}

func (c *RemoteNodeClient) MemoryLint() (*memory.LintReport, error) {
	var out memory.LintReport
	if err := c.doJSON(http.MethodGet, "/ui/memory/lint", nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryDiff() (*memory.DiffReport, error) {
	var out memory.DiffReport
	if err := c.doJSON(http.MethodGet, "/ui/memory/diff", nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryVerify() (*memory.VerifyReport, error) {
	var out memory.VerifyReport
	if err := c.doJSON(http.MethodGet, "/ui/memory/verify", nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryCommit(req memory.CommitRequest) (*memory.CommitResponse, error) {
	var out memory.CommitResponse
	if err := c.doJSON(http.MethodPost, "/ui/memory/commit", req, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryDiscardChanges() error {
	return c.doJSON(http.MethodPost, "/ui/memory/discard", nil, nil)
}

func (c *RemoteNodeClient) MemoryListRuns(limit int) ([]memory.RunRecord, error) {
	var out []memory.RunRecord
	if err := c.doJSON(http.MethodGet, "/ui/memory/runs?limit="+strconv.Itoa(limit), nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryRecentActivity(limit int) []memory.ActivityItem {
	var out []memory.ActivityItem
	_ = c.doJSON(http.MethodGet, "/ui/memory/activity?limit="+strconv.Itoa(limit), nil, &out)
	return out
}

func (c *RemoteNodeClient) MemorySessionLinks() map[string]memory.SessionMemoryLink {
	var out map[string]memory.SessionMemoryLink
	_ = c.doJSON(http.MethodGet, "/ui/memory/session-links", nil, &out)
	if out == nil {
		return map[string]memory.SessionMemoryLink{}
	}
	return out
}

func (c *RemoteNodeClient) MemoryStartDistill(weekly bool) error {
	return c.doJSON(http.MethodPost, "/ui/memory/distill/start", map[string]bool{"weekly": weekly}, nil)
}

func (c *RemoteNodeClient) MemoryStopDistill() {
	_ = c.doJSON(http.MethodPost, "/ui/memory/distill/stop", nil, nil)
}

func (c *RemoteNodeClient) MemoryDistillSnapshot() memory.DistillSnapshot {
	var out memory.DistillSnapshot
	_ = c.doJSON(http.MethodGet, "/ui/memory/distill/snapshot", nil, &out)
	return out
}

func (c *RemoteNodeClient) MemoryCopyablePrompt(weekly bool) string {
	var resp struct {
		Prompt string `json:"prompt"`
	}
	q := "0"
	if weekly {
		q = "1"
	}
	_ = c.doJSON(http.MethodGet, "/ui/memory/distill/prompt?weekly="+q, nil, &resp)
	return resp.Prompt
}

func (c *RemoteNodeClient) MemoryCopyablePromptForTarget(opts memory.DistillStartOptions) (string, error) {
	var resp struct {
		Prompt string `json:"prompt"`
	}
	body := distillStartIPCRequest{
		DistillStartOptions: opts,
		Weekly:              opts.Kind == memory.TaskWeekly,
	}
	if err := c.doJSON(http.MethodPost, "/ui/memory/distill/prompt", body, &resp); err != nil {
		return "", err
	}
	return resp.Prompt, nil
}

func (c *RemoteNodeClient) MemorySearchUnified(query string, limit int) (memory.UnifiedSearchResult, error) {
	var out memory.UnifiedSearchResult
	path := "/ui/memory/search/unified?q=" + urlQueryEscape(query) + "&limit=" + strconv.Itoa(limit)
	if err := c.doJSON(http.MethodGet, path, nil, &out); err != nil {
		return memory.UnifiedSearchResult{}, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryDeleteInboxItem(id string) bool {
	if strings.TrimSpace(id) == "" {
		return false
	}
	return c.doJSON(http.MethodDelete, "/ui/memory/inbox?id="+urlQueryEscape(id), nil, nil) == nil
}

func (c *RemoteNodeClient) MemoryStartDistillWithOptions(opts memory.DistillStartOptions) error {
	body := distillStartIPCRequest{
		DistillStartOptions: opts,
		Weekly:              opts.Kind == memory.TaskWeekly,
	}
	return c.doJSON(http.MethodPost, "/ui/memory/distill/start", body, nil)
}

func (c *RemoteNodeClient) MemoryCalendarMonth(year, month int) (memory.CalendarMonthSummary, error) {
	var out memory.CalendarMonthSummary
	path := "/ui/memory/calendar?year=" + strconv.Itoa(year) + "&month=" + strconv.Itoa(month)
	if err := c.doJSON(http.MethodGet, path, nil, &out); err != nil {
		return memory.CalendarMonthSummary{}, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryCalendarDayEntries(dateKey string) ([]memory.CalendarDaySessionItem, error) {
	var out []memory.CalendarDaySessionItem
	if err := c.doJSON(http.MethodGet, "/ui/memory/calendar/day?date="+urlQueryEscape(dateKey), nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryRecentBacklogDays(days int) ([]memory.CalendarDaySummary, error) {
	var out []memory.CalendarDaySummary
	if err := c.doJSON(http.MethodGet, "/ui/memory/backlog?days="+strconv.Itoa(days), nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryWeeklySummaries(weeks int) ([]memory.WeeklySummary, error) {
	var out []memory.WeeklySummary
	if err := c.doJSON(http.MethodGet, "/ui/memory/weekly-summaries?weeks="+strconv.Itoa(weeks), nil, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryStartBackfill(opts memory.BackfillStartOptions) error {
	return c.doJSON(http.MethodPost, "/ui/memory/backfill/start", opts, nil)
}

func (c *RemoteNodeClient) MemoryCancelBackfill() {
	_ = c.doJSON(http.MethodPost, "/ui/memory/backfill/cancel", nil, nil)
}

func (c *RemoteNodeClient) MemoryResumeBackfill() error {
	return c.doJSON(http.MethodPost, "/ui/memory/backfill/resume", nil, nil)
}

func (c *RemoteNodeClient) MemoryClearBackfill() {
	_ = c.doJSON(http.MethodPost, "/ui/memory/backfill/clear", nil, nil)
}

func (c *RemoteNodeClient) MemorySelectBackfillLogDate(key string) {
	_ = c.doJSON(http.MethodPost, "/ui/memory/backfill/select-log", map[string]string{"key": key}, nil)
}

func (c *RemoteNodeClient) MemoryBackfillSnapshot() memory.BackfillQueueState {
	var out memory.BackfillQueueState
	_ = c.doJSON(http.MethodGet, "/ui/memory/backfill/status", nil, &out)
	return out
}

func (c *RemoteNodeClient) MemoryStartFixBrokenLinks(issues []memory.LintIssue) error {
	return c.doJSON(http.MethodPost, "/ui/memory/fix/broken-links", map[string]any{"issues": issues}, nil)
}

func (c *RemoteNodeClient) MemoryStartFixGuardrails() error {
	return c.doJSON(http.MethodPost, "/ui/memory/fix/guardrails", nil, nil)
}

func (c *RemoteNodeClient) MemoryStartFixLintIssues(category memory.LintFixCategory, issues []memory.LintIssue) error {
	return c.doJSON(http.MethodPost, "/ui/memory/fix/lint", map[string]any{"category": category, "issues": issues}, nil)
}

func (c *RemoteNodeClient) MemoryStartFixAllHealthIssues() error {
	return c.doJSON(http.MethodPost, "/ui/memory/fix/all", nil, nil)
}

func (c *RemoteNodeClient) MemoryStartFixHealthErrors() error {
	return c.doJSON(http.MethodPost, "/ui/memory/fix/errors", nil, nil)
}

func (c *RemoteNodeClient) MemoryRunnerCatalog(force bool) memory.RunnerCatalog {
	var out memory.RunnerCatalog
	q := "0"
	if force {
		q = "1"
	}
	_ = c.doJSON(http.MethodGet, "/ui/memory/runner/catalog?force="+q, nil, &out)
	return out
}

func (c *RemoteNodeClient) MemoryCachedRunnerCatalog() (memory.RunnerCatalog, bool) {
	var resp struct {
		OK      bool                 `json:"ok"`
		Catalog memory.RunnerCatalog `json:"catalog"`
	}
	if err := c.doJSON(http.MethodGet, "/ui/memory/runner/catalog/cached", nil, &resp); err != nil {
		return memory.RunnerCatalog{}, false
	}
	return resp.Catalog, resp.OK
}

func (c *RemoteNodeClient) MemoryActiveThinkingOptions() []memory.ThinkingOption {
	var out []memory.ThinkingOption
	_ = c.doJSON(http.MethodGet, "/ui/memory/runner/thinking-options", nil, &out)
	if out == nil {
		return []memory.ThinkingOption{}
	}
	return out
}

func (c *RemoteNodeClient) MemoryTestACP() memory.ACPTestResult {
	var out memory.ACPTestResult
	if err := c.doJSON(http.MethodPost, "/ui/memory/runner/test-acp", nil, &out); err != nil {
		return memory.ACPTestResult{OK: false, Error: err.Error()}
	}
	return out
}

func (c *RemoteNodeClient) MemoryLastACPTestResult() *memory.ACPTestResult {
	var out *memory.ACPTestResult
	if err := c.doJSON(http.MethodGet, "/ui/memory/runner/test-acp/last", nil, &out); err != nil {
		return nil
	}
	return out
}

func (c *RemoteNodeClient) MemoryToolStatus() MemoryToolStatus {
	var out MemoryToolStatus
	_ = c.doJSON(http.MethodGet, "/ui/memory/tools", nil, &out)
	return out
}

func (c *RemoteNodeClient) MemoryInstallAllTools() error {
	return c.doJSON(http.MethodPost, "/ui/memory/tools/install", nil, nil)
}

func (c *RemoteNodeClient) MemoryWikiSkillStatus() memory.WikiSkillStatus {
	var out memory.WikiSkillStatus
	_ = c.doJSON(http.MethodGet, "/ui/memory/wiki-skill/status", nil, &out)
	if out.VaultSkills == nil {
		out.VaultSkills = []memory.WikiSkillSummary{}
	}
	return out
}

func (c *RemoteNodeClient) MemorySyncWikiSkill() (*memory.WikiSkillSummary, error) {
	var out memory.WikiSkillSummary
	if err := c.doJSON(http.MethodPost, "/ui/memory/wiki-skill/sync", nil, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) MemoryDiscoverRepoSkills(source string) ([]memory.WikiSkillSummary, error) {
	var out []memory.WikiSkillSummary
	if err := c.doJSON(http.MethodPost, "/ui/memory/wiki-skill/discover", map[string]string{"source": source}, &out); err != nil {
		return nil, err
	}
	return out, nil
}

func (c *RemoteNodeClient) MemoryImportCustomWikiSkill(localPath, preferredName string) (*memory.WikiSkillSummary, error) {
	var out memory.WikiSkillSummary
	if err := c.doJSON(http.MethodPost, "/ui/memory/wiki-skill/import", map[string]string{"path": localPath, "name": preferredName}, &out); err != nil {
		return nil, err
	}
	return &out, nil
}

func (c *RemoteNodeClient) RestartCoreServices() error {
	return c.doJSON(http.MethodPost, "/ui/core/restart", nil, nil)
}

func urlQueryEscape(s string) string {
	var b []byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~' {
			b = append(b, c)
		} else {
			const hex = "0123456789ABCDEF"
			b = append(b, '%', hex[c>>4], hex[c&15])
		}
	}
	return string(b)
}
