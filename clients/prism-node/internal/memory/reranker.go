// SPDX-License-Identifier: MIT
package memory

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strings"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
)

const (
	// EnvRerankAPIKey overrides MemoryConfig.RerankAPIKey when non-empty.
	EnvRerankAPIKey = "PRISM_MEMORY_RERANK_API_KEY"

	sag2RerankTopK        = 24
	sag2RerankMaxDocRunes = 600
	sag2RerankWeight      = 0.65
	sag2OrigScoreWeight   = 0.35
	maxRerankResponseSize = 2 << 20
)

// Reranker applies optional external reranking (rerank_api or openai_decision)
// with strict timeout bounding and silent degradation to Phase 2 scores.
type Reranker struct {
	httpClient *http.Client
}

// NewReranker constructs a Reranker client.
func NewReranker() *Reranker {
	return &Reranker{
		httpClient: &http.Client{
			Transport: &http.Transport{
				Proxy:               http.ProxyFromEnvironment,
				MaxIdleConnsPerHost: 4,
			},
		},
	}
}

// ResolveRerankAPIKey prefers PRISM_MEMORY_RERANK_API_KEY over config.RerankAPIKey.
func ResolveRerankAPIKey(cfg Config) string {
	if envKey := strings.TrimSpace(os.Getenv(EnvRerankAPIKey)); envKey != "" {
		return envKey
	}
	return strings.TrimSpace(cfg.RerankAPIKey)
}

func effectiveRerankTimeout(ms int) time.Duration {
	if ms <= 0 {
		ms = config.DefaultMemoryRerankTimeout
	} else if ms < config.MinMemoryRerankTimeout {
		ms = config.MinMemoryRerankTimeout
	} else if ms > config.MaxMemoryRerankTimeout {
		ms = config.MaxMemoryRerankTimeout
	}
	return time.Duration(ms) * time.Millisecond
}

func isLoopbackEndpoint(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return false
	}
	host := strings.TrimSpace(u.Hostname())
	if host == "" {
		return false
	}
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func isValidRerankEndpoint(raw string) bool {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	return (scheme == "http" || scheme == "https") && strings.TrimSpace(u.Host) != ""
}

func resolveRerankEndpointURL(raw, provider string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return strings.TrimSpace(raw)
	}
	p := strings.TrimRight(u.Path, "/")
	switch strings.ToLower(strings.TrimSpace(provider)) {
	case config.MemoryRerankAPI:
		if !strings.HasSuffix(p, "/rerank") {
			if strings.HasSuffix(p, "/v1") || strings.Contains(p, "/v1/") {
				p += "/rerank"
			} else {
				p += "/v1/rerank"
			}
		}
	case config.MemoryRerankOpenAIDecision:
		if !strings.HasSuffix(p, "/chat/completions") {
			if strings.HasSuffix(p, "/v1") || strings.Contains(p, "/v1/") {
				p += "/chat/completions"
			} else {
				p += "/v1/chat/completions"
			}
		}
	}
	u.Path = p
	u.RawPath = ""
	return u.String()
}

// IsRerankerEnabled reports whether the config enables an external reranker with usable endpoint & auth.
func IsRerankerEnabled(cfg Config) bool {
	provider := strings.ToLower(strings.TrimSpace(cfg.RerankProvider))
	if provider != config.MemoryRerankAPI && provider != config.MemoryRerankOpenAIDecision {
		return false
	}
	if !isValidRerankEndpoint(cfg.RerankEndpoint) {
		return false
	}
	if !isLoopbackEndpoint(cfg.RerankEndpoint) && ResolveRerankAPIKey(cfg) == "" {
		return false
	}
	return true
}

func shouldApplyRerank(rawRerank string, query string, cfg Config) bool {
	if strings.TrimSpace(query) == "" {
		return false
	}
	switch strings.ToLower(strings.TrimSpace(rawRerank)) {
	case "off", "false", "0", "no":
		return false
	}
	return IsRerankerEnabled(cfg)
}

// RerankScores fetches relevance scores in [0, 1] indexed by candidate position.
// On any error, timeout, non-2xx status, or malformed payload it returns nil silently.
func (r *Reranker) RerankScores(parentCtx context.Context, cfg Config, query string, documents []string) map[int]float64 {
	if r == nil || len(documents) == 0 || !IsRerankerEnabled(cfg) {
		return nil
	}
	provider := strings.ToLower(strings.TrimSpace(cfg.RerankProvider))
	endpoint := resolveRerankEndpointURL(cfg.RerankEndpoint, provider)
	apiKey := ResolveRerankAPIKey(cfg)
	timeout := effectiveRerankTimeout(cfg.RerankTimeoutMs)

	if parentCtx == nil {
		parentCtx = context.Background()
	}
	ctx, cancel := context.WithTimeout(parentCtx, timeout)
	defer cancel()

	client := r.httpClient
	if client == nil {
		client = http.DefaultClient
	}

	var scores map[int]float64
	switch provider {
	case config.MemoryRerankAPI:
		scores = callRerankAPI(ctx, client, endpoint, apiKey, cfg.RerankModel, query, documents)
	case config.MemoryRerankOpenAIDecision:
		scores = callOpenAIDecision(ctx, client, endpoint, apiKey, cfg.RerankModel, query, documents)
	default:
		return nil
	}
	if len(scores) == 0 {
		return nil
	}
	return normalizeScoreMapUnit(scores)
}

func callRerankAPI(ctx context.Context, client *http.Client, endpoint, apiKey, model, query string, documents []string) map[int]float64 {
	payload := map[string]any{
		"query":     query,
		"documents": documents,
		"top_n":     len(documents),
	}
	if m := strings.TrimSpace(model); m != "" {
		payload["model"] = m
	}
	body, err := doRerankPost(ctx, client, endpoint, apiKey, payload)
	if err != nil {
		return nil
	}
	var resp struct {
		Results []struct {
			Index          int     `json:"index"`
			RelevanceScore float64 `json:"relevance_score"`
		} `json:"results"`
	}
	if err := json.Unmarshal(body, &resp); err != nil || len(resp.Results) == 0 {
		return nil
	}
	out := make(map[int]float64, len(resp.Results))
	for _, it := range resp.Results {
		if it.Index < 0 || it.Index >= len(documents) {
			continue
		}
		if math.IsNaN(it.RelevanceScore) || math.IsInf(it.RelevanceScore, 0) {
			continue
		}
		out[it.Index] = it.RelevanceScore
	}
	return out
}

func callOpenAIDecision(ctx context.Context, client *http.Client, endpoint, apiKey, model, query string, documents []string) map[int]float64 {
	var sb strings.Builder
	sb.WriteString("Query: ")
	sb.WriteString(query)
	sb.WriteString("\n\nCandidates:\n")
	for i, doc := range documents {
		fmt.Fprintf(&sb, "[%d] %s\n\n", i, doc)
	}
	payload := map[string]any{
		"temperature":     0,
		"response_format": map[string]string{"type": "json_object"},
		"messages": []map[string]string{
			{
				"role":    "system",
				"content": `Score each candidate's relevance to the query from 0.0 to 1.0. Return ONLY JSON: {"scores":[s0,s1,...]} with exact length matching the candidates.`,
			},
			{
				"role":    "user",
				"content": sb.String(),
			},
		},
	}
	if m := strings.TrimSpace(model); m != "" {
		payload["model"] = m
	}
	body, err := doRerankPost(ctx, client, endpoint, apiKey, payload)
	if err != nil {
		return nil
	}
	return parseOpenAIDecisionScores(body, len(documents))
}

func doRerankPost(ctx context.Context, client *http.Client, endpoint, apiKey string, payload any) ([]byte, error) {
	rawReq, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(rawReq))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("rerank status %d", resp.StatusCode)
	}
	return io.ReadAll(io.LimitReader(resp.Body, maxRerankResponseSize))
}

func parseOpenAIDecisionScores(body []byte, count int) map[int]float64 {
	if scores := parseScoresPayload(body, count); len(scores) > 0 {
		return scores
	}
	var envelope struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(body, &envelope); err != nil || len(envelope.Choices) == 0 {
		return nil
	}
	content := stripJSONCodeFence(envelope.Choices[0].Message.Content)
	if content == "" {
		return nil
	}
	return parseScoresPayload([]byte(content), count)
}

func parseScoresPayload(raw []byte, count int) map[int]float64 {
	var arr []float64
	if err := json.Unmarshal(raw, &arr); err == nil && len(arr) > 0 {
		return sliceToScoreMap(arr, count)
	}
	var obj struct {
		Scores  []float64 `json:"scores"`
		Results []struct {
			Index          int     `json:"index"`
			RelevanceScore float64 `json:"relevance_score"`
		} `json:"results"`
	}
	if err := json.Unmarshal(raw, &obj); err != nil {
		return nil
	}
	if len(obj.Scores) > 0 {
		return sliceToScoreMap(obj.Scores, count)
	}
	if len(obj.Results) > 0 {
		out := make(map[int]float64, len(obj.Results))
		for _, it := range obj.Results {
			if it.Index >= 0 && it.Index < count && !math.IsNaN(it.RelevanceScore) && !math.IsInf(it.RelevanceScore, 0) {
				out[it.Index] = it.RelevanceScore
			}
		}
		return out
	}
	return nil
}

func sliceToScoreMap(vals []float64, count int) map[int]float64 {
	out := make(map[int]float64, count)
	n := len(vals)
	if count < n {
		n = count
	}
	for i := 0; i < n; i++ {
		if math.IsNaN(vals[i]) || math.IsInf(vals[i], 0) {
			continue
		}
		out[i] = vals[i]
	}
	return out
}

func stripJSONCodeFence(s string) string {
	trimmed := strings.TrimSpace(s)
	if !strings.HasPrefix(trimmed, "```") {
		return trimmed
	}
	if nl := strings.IndexByte(trimmed, '\n'); nl >= 0 {
		trimmed = trimmed[nl+1:]
	}
	if end := strings.LastIndex(trimmed, "```"); end >= 0 {
		trimmed = trimmed[:end]
	}
	return strings.TrimSpace(trimmed)
}

func normalizeScoreMapUnit(scores map[int]float64) map[int]float64 {
	allUnit := true
	minV := math.Inf(1)
	maxV := math.Inf(-1)
	for _, v := range scores {
		if v < 0 || v > 1 {
			allUnit = false
		}
		if v < minV {
			minV = v
		}
		if v > maxV {
			maxV = v
		}
	}
	if allUnit {
		return scores
	}
	out := make(map[int]float64, len(scores))
	span := maxV - minV
	for k, v := range scores {
		if span <= 0 {
			out[k] = 1.0
		} else {
			out[k] = (v - minV) / span
		}
	}
	return out
}

func applyRerankToSearchResponse(
	ctx context.Context,
	reranker *Reranker,
	cfg Config,
	query string,
	resp SearchResponse,
	requestedMode string,
	limit int,
) SearchResponse {
	resp.Mode = requestedMode
	wantPassages := requestedMode == "passages" || requestedMode == "hybrid"

	candidates := resp.Passages
	if len(candidates) == 0 || reranker == nil {
		return finalizeSearchSlice(resp, wantPassages, limit)
	}

	topN := len(candidates)
	if topN > sag2RerankTopK {
		topN = sag2RerankTopK
	}
	head := make([]MatchedChunk, topN)
	copy(head, candidates[:topN])

	noteByPath := make(map[string]NoteRecord, len(resp.Items))
	for _, it := range resp.Items {
		noteByPath[it.Path] = it
	}

	docs := make([]string, topN)
	maxOrig := 0.0
	for i, c := range head {
		if c.Score > maxOrig {
			maxOrig = c.Score
		}
		title := ""
		if n, ok := noteByPath[c.Path]; ok {
			title = n.Title
		}
		docs[i] = truncateRunes(strings.TrimSpace(title+"\n"+c.HeadingPath+"\n"+c.Snippet), sag2RerankMaxDocRunes)
	}
	if maxOrig <= 0 {
		maxOrig = 1.0
	}

	scores := reranker.RerankScores(ctx, cfg, query, docs)
	if len(scores) == 0 {
		return finalizeSearchSlice(resp, wantPassages, limit)
	}

	for i := range head {
		rs, ok := scores[i]
		if !ok {
			rs = 0
		}
		origNorm := head[i].Score / maxOrig
		if origNorm < 0 {
			origNorm = 0
		} else if origNorm > 1 {
			origNorm = 1
		}
		head[i].Score = sag2RerankWeight*rs + sag2OrigScoreWeight*origNorm
	}

	sort.SliceStable(head, func(i, j int) bool {
		if head[i].Score != head[j].Score {
			return head[i].Score > head[j].Score
		}
		if head[i].Hop != head[j].Hop {
			return head[i].Hop < head[j].Hop
		}
		if head[i].Path != head[j].Path {
			return head[i].Path < head[j].Path
		}
		return head[i].StartLine < head[j].StartLine
	})

	// Rebuild note items preserving reranked chunk order, top-3 matched_chunks, and snippet prefix.
	noteIdx := make(map[string]int, len(noteByPath))
	rebuilt := make([]NoteRecord, 0, len(resp.Items))
	for _, mc := range head {
		if idx, exists := noteIdx[mc.Path]; exists {
			if len(rebuilt[idx].MatchedChunks) < 3 {
				rebuilt[idx].MatchedChunks = append(rebuilt[idx].MatchedChunks, mc)
			}
			continue
		}
		n, ok := noteByPath[mc.Path]
		if !ok {
			continue
		}
		n.Snippet = formatChunkSnippet(mc.HeadingPath, mc.StartLine, mc.EndLine, mc.Snippet)
		n.MatchedChunks = []MatchedChunk{mc}
		noteIdx[mc.Path] = len(rebuilt)
		rebuilt = append(rebuilt, n)
	}
	for _, orig := range resp.Items {
		if _, exists := noteIdx[orig.Path]; !exists {
			scaledChunks := make([]MatchedChunk, len(orig.MatchedChunks))
			for i, mc := range orig.MatchedChunks {
				mc.Score = scaleTailScore(mc.Score, maxOrig)
				scaledChunks[i] = mc
			}
			orig.MatchedChunks = scaledChunks
			rebuilt = append(rebuilt, orig)
		}
	}

	tail := make([]MatchedChunk, len(candidates)-topN)
	for i, c := range candidates[topN:] {
		c.Score = scaleTailScore(c.Score, maxOrig)
		tail[i] = c
	}

	resp.Items = rebuilt
	resp.Passages = append(head, tail...)
	return finalizeSearchSlice(resp, wantPassages, limit)
}

func scaleTailScore(score, maxOrig float64) float64 {
	origNorm := score / maxOrig
	if origNorm < 0 {
		origNorm = 0
	} else if origNorm > 1 {
		origNorm = 1
	}
	return sag2OrigScoreWeight * origNorm
}

func finalizeSearchSlice(resp SearchResponse, wantPassages bool, limit int) SearchResponse {
	if limit > 0 && len(resp.Items) > limit {
		resp.Items = resp.Items[:limit]
	}
	if resp.Items == nil {
		resp.Items = []NoteRecord{}
	}
	if wantPassages {
		if limit > 0 && len(resp.Passages) > limit {
			resp.Passages = resp.Passages[:limit]
		}
	} else {
		resp.Passages = nil
	}
	return resp
}

func truncateRunes(s string, maxRunes int) string {
	if maxRunes <= 0 {
		return ""
	}
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	return string(runes[:maxRunes])
}
