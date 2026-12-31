// SPDX-License-Identifier: MIT
package memory

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

func setupRerankTestService(t *testing.T, cfgMod func(*Config)) *Service {
	t.Helper()
	vault := t.TempDir()
	dataDir := t.TempDir()
	writeFile(t, vault, "10-Wiki/a.md", "# Alpha Search Topic\n\nAlpha search topic body overview.\n")
	writeFile(t, vault, "10-Wiki/b.md", "# Other Note\n\nMentions search topic with deep solution details.\n")
	writeFile(t, vault, "10-Wiki/c.md", "# Third Note\n\nSearch topic appendix and [[10-Wiki/d]].\n")
	writeFile(t, vault, "10-Wiki/d.md", "# Linked Neighbor\n\nConnected by wikilink edge.\n")

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	if cfgMod != nil {
		cfgMod(&cfg)
	}
	cfg.Normalize()

	svc, err := NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	t.Cleanup(func() { _ = svc.Close() })
	if _, err := svc.Reindex(true); err != nil {
		t.Fatalf("Reindex: %v", err)
	}
	return svc
}

func TestRerankerAPISuccessAndEnvKeyPrecedence(t *testing.T) {
	var seenAuth string
	var seenPath string
	var seenModel string
	var seenTopN int
	var callCount atomic.Int32

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		callCount.Add(1)
		seenAuth = r.Header.Get("Authorization")
		seenPath = r.URL.Path
		var req struct {
			Model     string   `json:"model"`
			Query     string   `json:"query"`
			Documents []string `json:"documents"`
			TopN      int      `json:"top_n"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "bad json", http.StatusBadRequest)
			return
		}
		seenModel = req.Model
		seenTopN = req.TopN

		// Promote whichever document contains "deep solution details" (10-Wiki/b.md) to #1.
		results := make([]map[string]any, 0, len(req.Documents))
		for i, doc := range req.Documents {
			score := 0.1
			if strings.Contains(doc, "deep solution details") {
				score = 0.99
			}
			results = append(results, map[string]any{"index": i, "relevance_score": score})
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{"results": results})
	}))
	defer srv.Close()

	// 1. Loopback endpoint works with NO API key.
	svcLoopback := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankAPI
		cfg.RerankEndpoint = srv.URL + "/v1/rerank"
		cfg.RerankModel = "bge-reranker-v2"
		cfg.RerankAPIKey = ""
	})
	resp := svcLoopback.Search(SearchFilter{Query: "search topic", Mode: "passages", Limit: 10})
	if callCount.Load() != 1 {
		t.Fatalf("expected 1 rerank call, got %d", callCount.Load())
	}
	if seenAuth != "" {
		t.Fatalf("expected empty Authorization header for keyless loopback, got %q", seenAuth)
	}
	if seenModel != "bge-reranker-v2" || seenTopN != 3 {
		t.Fatalf("unexpected rerank request: model=%q top_n=%d", seenModel, seenTopN)
	}
	if seenPath != "/v1/rerank" {
		t.Fatalf("expected request path /v1/rerank, got %q", seenPath)
	}
	if len(resp.Items) == 0 || resp.Items[0].Path != "10-Wiki/b.md" {
		t.Fatalf("expected 10-Wiki/b.md reranked to #1, got %+v", resp.Items)
	}
	if resp.Mode != "passages" || len(resp.Passages) == 0 || resp.Passages[0].Path != "10-Wiki/b.md" {
		t.Fatalf("expected passages reranked to 10-Wiki/b.md first, got mode=%q passages=%+v", resp.Mode, resp.Passages)
	}

	// 2. Explicit rerank=off skips calling the server.
	before := callCount.Load()
	_ = svcLoopback.Search(SearchFilter{Query: "search topic", Rerank: "off", Limit: 10})
	if callCount.Load() != before {
		t.Fatalf("expected rerank=off to skip HTTP call")
	}

	// 3. Env var PRISM_MEMORY_RERANK_API_KEY overrides config.RerankAPIKey.
	t.Setenv(EnvRerankAPIKey, "env-secret-token")
	svcKey := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankAPI
		cfg.RerankEndpoint = srv.URL + "/v1/rerank"
		cfg.RerankAPIKey = "config-secret-token"
	})
	_ = svcKey.Search(SearchFilter{Query: "search topic", Mode: "notes", Limit: 10})
	if seenAuth != "Bearer env-secret-token" {
		t.Fatalf("expected env API key precedence, got Authorization=%q", seenAuth)
	}
}

func TestRerankerOpenAIDecisionAndSilentDegradation(t *testing.T) {
	// 1. OpenAI chat envelope with fenced JSON scores promotes 10-Wiki/b.md to #1.
	var seenOpenAIPath string
	srvOpenAI := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenOpenAIPath = r.URL.Path
		var body struct {
			Messages []struct {
				Content string `json:"content"`
			} `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		userMsg := ""
		if len(body.Messages) > 1 {
			userMsg = body.Messages[1].Content
		}
		// Build scores aligned to candidate order [0], [1], [2].
		scores := []float64{0.1, 0.1, 0.1}
		for _, block := range strings.Split(userMsg, "\n\n") {
			if strings.HasPrefix(block, "[0]") && strings.Contains(block, "deep solution") {
				scores[0] = 0.95
			} else if strings.HasPrefix(block, "[1]") && strings.Contains(block, "deep solution") {
				scores[1] = 0.95
			} else if strings.HasPrefix(block, "[2]") && strings.Contains(block, "deep solution") {
				scores[2] = 0.95
			}
		}
		rawScores, _ := json.Marshal(map[string]any{"scores": scores})
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"choices": []map[string]any{
				{"message": map[string]string{"content": "```json\n" + string(rawScores) + "\n```"}},
			},
		})
	}))
	defer srvOpenAI.Close()

	svcOpenAI := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankOpenAIDecision
		cfg.RerankEndpoint = srvOpenAI.URL
		cfg.RerankModel = "gpt-4o-mini"
	})
	resp := svcOpenAI.Search(SearchFilter{Query: "search topic", Mode: "notes", Limit: 10})
	if seenOpenAIPath != "/v1/chat/completions" {
		t.Fatalf("expected auto-completed path /v1/chat/completions, got %q", seenOpenAIPath)
	}
	if len(resp.Items) == 0 || resp.Items[0].Path != "10-Wiki/b.md" {
		t.Fatalf("expected openai_decision to rerank 10-Wiki/b.md to #1, got %+v", resp.Items)
	}
	if resp.Passages != nil {
		t.Fatalf("expected passages omitted for mode=notes, got %+v", resp.Passages)
	}

	// 2. HTTP 500 degrades silently back to Phase 2 ranking (10-Wiki/a.md title hit first).
	srv500 := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "internal error", http.StatusInternalServerError)
	}))
	defer srv500.Close()
	svc500 := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankAPI
		cfg.RerankEndpoint = srv500.URL
	})
	r500 := svc500.Search(SearchFilter{Query: "search topic", Limit: 10})
	if !r500.OK || len(r500.Items) == 0 || r500.Items[0].Path != "10-Wiki/a.md" {
		t.Fatalf("expected silent fallback to Phase 2 on 500, got %+v", r500)
	}

	// 3. Timeout degrades silently within configured bound.
	srvSlow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(350 * time.Millisecond)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"results":[{"index":0,"relevance_score":1.0}]}`))
	}))
	defer srvSlow.Close()
	svcSlow := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankAPI
		cfg.RerankEndpoint = srvSlow.URL
		cfg.RerankTimeoutMs = 100
	})
	start := time.Now()
	rSlow := svcSlow.Search(SearchFilter{Query: "search topic", Limit: 10})
	elapsed := time.Since(start)
	if !rSlow.OK || len(rSlow.Items) == 0 || rSlow.Items[0].Path != "10-Wiki/a.md" {
		t.Fatalf("expected silent fallback on timeout, got %+v", rSlow)
	}
	if elapsed >= 300*time.Millisecond {
		t.Fatalf("expected rerank timeout near 100ms, took %v", elapsed)
	}

	// 4. Malformed JSON degrades silently.
	srvBad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`not-valid-json`))
	}))
	defer srvBad.Close()
	svcBad := setupRerankTestService(t, func(cfg *Config) {
		cfg.RerankProvider = config.MemoryRerankOpenAIDecision
		cfg.RerankEndpoint = srvBad.URL
	})
	rBad := svcBad.Search(SearchFilter{Query: "search topic", Limit: 10})
	if !rBad.OK || len(rBad.Items) == 0 || rBad.Items[0].Path != "10-Wiki/a.md" {
		t.Fatalf("expected silent fallback on bad JSON, got %+v", rBad)
	}
}

func TestDefaultSearchHopsAndExplicitOverride(t *testing.T) {
	svc := setupRerankTestService(t, func(cfg *Config) {
		cfg.DefaultSearchHops = 2
	})

	// Omitted Hops (0) picks up DefaultSearchHops=2 and traverses [[10-Wiki/d]].
	rDef := svc.Search(SearchFilter{Query: "appendix", Limit: 10})
	if rDef.Hops != 2 {
		t.Fatalf("expected default hops=2 from config, got %d", rDef.Hops)
	}
	foundLinked := false
	for _, it := range rDef.Items {
		if it.Path == "10-Wiki/d.md" {
			foundLinked = true
		}
	}
	if !foundLinked {
		t.Fatalf("expected linked neighbor 10-Wiki/d.md in default 2-hop search, got %+v", rDef.Items)
	}

	// Explicit Hops=1 overrides DefaultSearchHops=2.
	rOne := svc.Search(SearchFilter{Query: "appendix", Hops: 1, Limit: 10})
	if rOne.Hops != 1 {
		t.Fatalf("expected explicit hops=1 override, got %d", rOne.Hops)
	}
	for _, it := range rOne.Items {
		if it.Path == "10-Wiki/d.md" {
			t.Fatalf("did not expect linked neighbor in explicit 1-hop search, got %+v", rOne.Items)
		}
	}

	// Config normalization clamps out-of-range values and keeps legacy defaults.
	c := Config{DefaultSearchHops: 9, RerankProvider: "unknown", RerankTimeoutMs: 99999}
	c.Normalize()
	if c.DefaultSearchHops != 2 || c.RerankProvider != config.MemoryRerankOff || c.RerankTimeoutMs != 5000 {
		t.Fatalf("unexpected normalized config: %+v", c)
	}
	c2 := Config{DefaultSearchHops: 0, RerankTimeoutMs: 10}
	c2.Normalize()
	if c2.DefaultSearchHops != 1 || c2.RerankTimeoutMs != 100 {
		t.Fatalf("unexpected normalized config2: %+v", c2)
	}

	// Direct numeric array parsing works for openai_decision.
	scores := parseOpenAIDecisionScores([]byte(`[0.2, 0.8, 1.5]`), 3)
	if len(scores) != 3 || scores[1] != 0.8 {
		t.Fatalf("unexpected array score parse: %+v", scores)
	}
}

func TestRerankerEndpointResolutionAndTailScoreMonotonicity(t *testing.T) {
	cases := []struct {
		raw      string
		provider string
		want     string
	}{
		{"http://127.0.0.1:11434", config.MemoryRerankAPI, "http://127.0.0.1:11434/v1/rerank"},
		{"http://127.0.0.1:11434/v1/", config.MemoryRerankAPI, "http://127.0.0.1:11434/v1/rerank"},
		{"https://api.jina.ai/v1/rerank/", config.MemoryRerankAPI, "https://api.jina.ai/v1/rerank"},
		{"https://api.openai.com", config.MemoryRerankOpenAIDecision, "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/v1/", config.MemoryRerankOpenAIDecision, "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/v1/chat/completions/", config.MemoryRerankOpenAIDecision, "https://api.openai.com/v1/chat/completions"},
	}
	for _, tc := range cases {
		if got := resolveRerankEndpointURL(tc.raw, tc.provider); got != tc.want {
			t.Fatalf("resolveRerankEndpointURL(%q, %q) = %q, want %q", tc.raw, tc.provider, got, tc.want)
		}
	}

	// Build 30 matching notes so limit=30 exercises >24 tail scaling.
	vault := t.TempDir()
	dataDir := t.TempDir()
	for i := 0; i < 30; i++ {
		title := "TailNote"
		if i < 5 {
			title = "MonotonicTarget Note"
		}
		writeFile(t, vault, "10-Wiki/note_"+string(rune('a'+i/10))+string(rune('0'+i%10))+".md",
			"# "+title+"\n\nContains monotonictarget keyword for ranking verification.\n")
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/rerank" {
			http.NotFound(w, r)
			return
		}
		var req struct {
			Documents []string `json:"documents"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		results := make([]map[string]any, len(req.Documents))
		for i := range req.Documents {
			results[i] = map[string]any{"index": i, "relevance_score": 0.5}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"results": results})
	}))
	defer srv.Close()

	cfg := config.DefaultMemoryConfig()
	cfg.VaultPath = vault
	cfg.RerankProvider = config.MemoryRerankAPI
	cfg.RerankEndpoint = srv.URL + "/" // trailing slash on base URL
	cfg.Normalize()

	svc, err := NewService(dataDir, cfg, nil, nil)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	defer svc.Close()
	if _, err := svc.Reindex(true); err != nil {
		t.Fatalf("Reindex: %v", err)
	}

	resp := svc.Search(SearchFilter{Query: "monotonictarget", Mode: "passages", Limit: 30})
	if len(resp.Passages) != 30 {
		t.Fatalf("expected 30 passages, got %d", len(resp.Passages))
	}
	for i := 1; i < len(resp.Passages); i++ {
		if resp.Passages[i].Score > resp.Passages[i-1].Score+1e-9 {
			t.Fatalf("passages score inversion at index %d: %.6f > %.6f (prev=%s cur=%s)",
				i, resp.Passages[i].Score, resp.Passages[i-1].Score, resp.Passages[i-1].Path, resp.Passages[i].Path)
		}
	}
	for i := 1; i < len(resp.Items); i++ {
		if len(resp.Items[i].MatchedChunks) > 0 && len(resp.Items[i-1].MatchedChunks) > 0 {
			if resp.Items[i].MatchedChunks[0].Score > resp.Items[i-1].MatchedChunks[0].Score+1e-9 {
				t.Fatalf("items tail score inversion at index %d: %.6f > %.6f",
					i, resp.Items[i].MatchedChunks[0].Score, resp.Items[i-1].MatchedChunks[0].Score)
			}
		}
	}
}
