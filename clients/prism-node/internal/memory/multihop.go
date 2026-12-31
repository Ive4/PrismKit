// SPDX-License-Identifier: MIT
package memory

import (
	"math"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

const (
	sag2Hop1TopKChunks   = 40
	sag2AnchorTopK       = 6
	sag2AnchorHeadBonus  = 0.25
	sag2Hop2MaxTerms     = 8
	sag2Hop2TopKChunks   = 30
	sag2Hop2DFMin        = 2
	sag2Hop2DFMaxRatio   = 0.20
	sag2Hop2DFMaxFloor   = 3
	sag2FusionHop2Weight = 0.70
	sag2FusionAncWeight  = 0.25
	sag2FusionViaWeight  = 0.05
	sag2FusionViaCap     = 3
)

var sag2Stopwords = map[string]bool{
	"the": true, "and": true, "for": true, "with": true, "this": true, "that": true,
	"from": true, "are": true, "was": true, "were": true, "not": true, "but": true,
	"has": true, "have": true, "had": true, "can": true, "will": true, "would": true,
	"should": true, "could": true, "into": true, "onto": true, "only": true, "also": true,
	"been": true, "being": true, "they": true, "them": true, "their": true, "then": true,
	"than": true, "when": true, "where": true, "which": true, "while": true, "what": true,
	"your": true, "our": true, "its": true, "all": true, "any": true, "more": true,
	"most": true, "some": true, "such": true, "use": true, "used": true, "using": true,
	"via": true, "per": true, "see": true, "may": true, "off": true, "out": true,
	"over": true, "under": true, "after": true, "before": true, "each": true, "both": true,
	"does": true, "did": true, "done": true, "one": true, "two": true, "new": true,
	"http": true, "https": true, "true": true, "false": true, "null": true,
	"com": true, "org": true, "net": true, "md": true,
	// High-frequency Chinese filler bigrams to prevent spurious Track B bridges.
	"所有": true, "使用": true, "通过": true, "进行": true, "可以": true, "以及": true,
	"因为": true, "所以": true, "避免": true, "完成": true, "直接": true, "默认": true,
	"不会": true, "不能": true, "不要": true, "为了": true, "方式": true, "没有": true,
	"已经": true, "或者": true, "其中": true, "这个": true, "那个": true, "一个": true,
	"我们": true, "你们": true, "他们": true, "相关": true, "其他": true, "如果": true,
	"支持": true, "需要": true, "包括": true, "然后": true, "这里": true, "那里": true,
	"时候": true, "问题": true, "情况": true,
}

type scoredChunkRow struct {
	note         NoteRecord
	tagsJSON     string
	aliasesJSON  string
	sourcesJSON  string
	reviewedInt  int
	chunkID      string
	ordinal      int
	headingPath  string
	startLine    int
	endLine      int
	content      string
	lexicalScore float64
	normScore    float64
	anchorScore  float64
	hop          int
	viaTerms     []string
}

func normalizeSearchMode(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "passage", "passages":
		return "passages"
	case "hybrid":
		return "hybrid"
	default:
		return "notes"
	}
}

func (s *Store) searchNotesMultiHopLocked(
	trimmed string,
	filter SearchFilter,
	limit int,
	mode string,
	inc, out map[string]int,
) SearchResponse {
	baseConds, baseArgs := buildNoteFilterConds(filter)
	queryTerms := extractQueryLowerTerms(trimmed)
	queryTermSet := make(map[string]bool, len(queryTerms))
	for _, qt := range queryTerms {
		queryTermSet[qt] = true
	}

	// Step 1: Hop 1 candidate chunks (Top B = 40).
	useLike := store.ContainsSingleCharCJKToken(trimmed)
	ftsQuery := store.BuildFTSMatchQuery(trimmed)
	var hop1 []scoredChunkRow
	if !useLike && ftsQuery != "" {
		hop1 = s.fetchHop1FTSLocked(ftsQuery, baseConds, baseArgs, sag2Hop1TopKChunks)
	} else {
		hop1 = s.fetchHop1LikeLocked(trimmed, baseConds, baseArgs, sag2Hop1TopKChunks)
	}

	if len(hop1) == 0 {
		return SearchResponse{
			OK:           true,
			Query:        trimmed,
			TotalMatched: 0,
			Items:        []NoteRecord{},
			Hops:         2,
			Mode:         mode,
		}
	}

	// Step 2: Normalize Hop 1 scores, add +0.25 heading hit bonus, select Top S = 6 Anchors.
	maxHop1Lex := 0.0
	for _, c := range hop1 {
		if c.lexicalScore > maxHop1Lex {
			maxHop1Lex = c.lexicalScore
		}
	}
	if maxHop1Lex <= 0 {
		maxHop1Lex = 1.0
	}
	for i := range hop1 {
		norm := hop1[i].lexicalScore / maxHop1Lex
		if norm < 0 {
			norm = 0
		}
		bonus := 0.0
		if headingMatchesAnyTerm(hop1[i].headingPath, queryTerms) {
			bonus = sag2AnchorHeadBonus
		}
		hop1[i].normScore = norm + bonus
		hop1[i].anchorScore = norm + bonus
		hop1[i].hop = 1
	}

	anchors := make([]scoredChunkRow, len(hop1))
	copy(anchors, hop1)
	sort.SliceStable(anchors, func(i, j int) bool {
		if anchors[i].anchorScore != anchors[j].anchorScore {
			return anchors[i].anchorScore > anchors[j].anchorScore
		}
		if anchors[i].lexicalScore != anchors[j].lexicalScore {
			return anchors[i].lexicalScore > anchors[j].lexicalScore
		}
		if anchors[i].note.Path != anchors[j].note.Path {
			return anchors[i].note.Path < anchors[j].note.Path
		}
		return anchors[i].ordinal < anchors[j].ordinal
	})
	if len(anchors) > sag2AnchorTopK {
		anchors = anchors[:sag2AnchorTopK]
	}

	hop1ChunkIDs := make(map[string]bool, len(hop1))
	for _, c := range hop1 {
		hop1ChunkIDs[c.chunkID] = true
	}

	// Step 3: Track A — explicit bidirectional 1-degree wikilink neighbors.
	trackAParent := map[string]float64{}
	anchorPaths := make([]string, 0, len(anchors))
	anchorPathScore := map[string]float64{}
	for _, anc := range anchors {
		if prev, ok := anchorPathScore[anc.note.Path]; !ok || anc.anchorScore > prev {
			if !ok {
				anchorPaths = append(anchorPaths, anc.note.Path)
			}
			anchorPathScore[anc.note.Path] = anc.anchorScore
		}
	}
	if len(anchorPaths) > 0 {
		for _, edge := range s.fetchBidirectionalNeighborsLocked(anchorPaths) {
			if _, isAnchor := anchorPathScore[edge.neighborPath]; isAnchor {
				continue
			}
			pScore := anchorPathScore[edge.anchorPath]
			if prev, ok := trackAParent[edge.neighborPath]; !ok || pScore > prev {
				trackAParent[edge.neighborPath] = pScore
			}
		}
	}

	// Step 4: Track B — SAG2 implicit vocab IDF bridge expansion.
	var totalChunks int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM note_chunks;`).Scan(&totalChunks)

	anchorHitCount := map[string]int{}
	termBestAnchor := map[string]float64{}
	for _, anc := range anchors {
		candTerms := extractAnchorCandidateTerms(anc.content, queryTerms, queryTermSet)
		for t := range candTerms {
			anchorHitCount[t]++
			if prev, ok := termBestAnchor[t]; !ok || anc.anchorScore > prev {
				termBestAnchor[t] = anc.anchorScore
			}
		}
	}

	var activatedTerms []string
	var hop2TrackB []scoredChunkRow
	if totalChunks > 0 && len(anchorHitCount) > 0 {
		maxDF := int(sag2Hop2DFMaxRatio * float64(totalChunks))
		if maxDF < sag2Hop2DFMaxFloor {
			maxDF = sag2Hop2DFMaxFloor
		}
		allCands := make([]string, 0, len(anchorHitCount))
		for t := range anchorHitCount {
			allCands = append(allCands, t)
		}
		docCounts := s.lookupVocabDocCountsLocked(allCands)

		type rankedTerm struct {
			term  string
			score float64
		}
		var surviving []rankedTerm
		nF := float64(totalChunks)
		for _, t := range allCands {
			df := docCounts[t]
			if df < sag2Hop2DFMin || df > maxDF {
				continue
			}
			dfF := float64(df)
			idf := math.Log((nF-dfF+0.5)/(dfF+0.5) + 1.0)
			if idf <= 0 {
				continue
			}
			surviving = append(surviving, rankedTerm{
				term:  t,
				score: float64(anchorHitCount[t]) * idf,
			})
		}
		sort.Slice(surviving, func(i, j int) bool {
			if surviving[i].score != surviving[j].score {
				return surviving[i].score > surviving[j].score
			}
			return surviving[i].term < surviving[j].term
		})
		if len(surviving) > sag2Hop2MaxTerms {
			surviving = surviving[:sag2Hop2MaxTerms]
		}
		for _, st := range surviving {
			activatedTerms = append(activatedTerms, st.term)
		}

		if len(activatedTerms) > 0 {
			orParts := make([]string, 0, len(activatedTerms))
			for _, t := range activatedTerms {
				esc := strings.ReplaceAll(t, `"`, `""`)
				orParts = append(orParts, `"`+esc+`"`)
			}
			orExpr := strings.Join(orParts, " OR ")
			hop2TrackB = s.fetchHop2FTSLocked(orExpr, baseConds, baseArgs, hop1ChunkIDs, sag2Hop2TopKChunks)
		}
	}

	// Step 5: Merge Track A and Track B candidates and compute fused Hop 2 scores.
	type hop2Entry struct {
		row        scoredChunkRow
		viaSet     map[string]bool
		viaList    []string
		bestParent float64
	}
	hop2ByChunk := map[string]*hop2Entry{}
	addVia := func(e *hop2Entry, v string) {
		if v == "" || e.viaSet[v] {
			return
		}
		e.viaSet[v] = true
		e.viaList = append(e.viaList, v)
	}

	maxHop2Lex := 0.0
	for _, c := range hop2TrackB {
		if c.lexicalScore > maxHop2Lex {
			maxHop2Lex = c.lexicalScore
		}
	}
	if maxHop2Lex <= 0 {
		maxHop2Lex = 1.0
	}

	for _, c := range hop2TrackB {
		matchedVia := findMatchedTermsInChunk(c, activatedTerms)
		bestParent := 0.0
		for _, t := range matchedVia {
			if p := termBestAnchor[t]; p > bestParent {
				bestParent = p
			}
		}
		e := &hop2Entry{
			row:        c,
			viaSet:     map[string]bool{},
			bestParent: bestParent,
		}
		for _, t := range matchedVia {
			addVia(e, t)
		}
		if len(e.viaList) == 0 && len(activatedTerms) > 0 {
			addVia(e, activatedTerms[0])
			if p := termBestAnchor[activatedTerms[0]]; p > e.bestParent {
				e.bestParent = p
			}
		}
		e.row.hop = 2
		hop2ByChunk[c.chunkID] = e
	}

	if len(trackAParent) > 0 {
		neighborPaths := make([]string, 0, len(trackAParent))
		for p := range trackAParent {
			neighborPaths = append(neighborPaths, p)
		}
		sort.Strings(neighborPaths)
		for _, nc := range s.fetchNeighborChunksLocked(neighborPaths, baseConds, baseArgs, queryTerms) {
			pScore := trackAParent[nc.note.Path]
			if existing, ok := hop2ByChunk[nc.chunkID]; ok {
				addVia(existing, "[[wikilink]]")
				if pScore > existing.bestParent {
					existing.bestParent = pScore
				}
				continue
			}
			e := &hop2Entry{
				row:        nc,
				viaSet:     map[string]bool{},
				bestParent: pScore,
			}
			addVia(e, "[[wikilink]]")
			e.row.hop = 2
			hop2ByChunk[nc.chunkID] = e
		}
	}

	allChunks := make([]scoredChunkRow, 0, len(hop1)+len(hop2ByChunk))
	allChunks = append(allChunks, hop1...)
	for _, e := range hop2ByChunk {
		hop2Norm := 0.0
		if len(e.viaList) == 1 && e.viaList[0] == "[[wikilink]]" {
			hop2Norm = 1.0
		} else if e.row.lexicalScore > 0 {
			hop2Norm = e.row.lexicalScore / maxHop2Lex
		}
		viaCount := len(e.viaList)
		if viaCount > sag2FusionViaCap {
			viaCount = sag2FusionViaCap
		}
		fused := sag2FusionHop2Weight*hop2Norm +
			sag2FusionAncWeight*e.bestParent +
			sag2FusionViaWeight*float64(viaCount)
		e.row.normScore = fused
		e.row.viaTerms = e.viaList
		allChunks = append(allChunks, e.row)
	}

	sort.SliceStable(allChunks, func(i, j int) bool {
		if allChunks[i].normScore != allChunks[j].normScore {
			return allChunks[i].normScore > allChunks[j].normScore
		}
		if allChunks[i].hop != allChunks[j].hop {
			return allChunks[i].hop < allChunks[j].hop
		}
		if allChunks[i].note.MtimeMs != allChunks[j].note.MtimeMs {
			return allChunks[i].note.MtimeMs > allChunks[j].note.MtimeMs
		}
		if allChunks[i].note.Path != allChunks[j].note.Path {
			return allChunks[i].note.Path < allChunks[j].note.Path
		}
		return allChunks[i].ordinal < allChunks[j].ordinal
	})

	// Deduplicate merged chunks by chunkID, keeping the highest-scoring first entry.
	seenChunkIDs := make(map[string]bool, len(allChunks))
	dedupChunks := make([]scoredChunkRow, 0, len(allChunks))
	for _, c := range allChunks {
		if seenChunkIDs[c.chunkID] {
			continue
		}
		seenChunkIDs[c.chunkID] = true
		dedupChunks = append(dedupChunks, c)
	}
	allChunks = dedupChunks

	// Aggregate notes preserving best chunk order.
	noteIdx := map[string]int{}
	var orderedNotes []NoteRecord
	for _, c := range allChunks {
		snippetQuery := trimmed
		if c.hop == 2 && len(c.viaTerms) > 0 && c.viaTerms[0] != "[[wikilink]]" {
			snippetQuery = c.viaTerms[0]
		}
		mc := MatchedChunk{
			ChunkID:     c.chunkID,
			Path:        c.note.Path,
			HeadingPath: c.headingPath,
			StartLine:   c.startLine,
			EndLine:     c.endLine,
			Snippet:     makeSnippet(c.content, snippetQuery, c.note.Title),
			Score:       c.normScore,
			Hop:         c.hop,
			ViaTerms:    c.viaTerms,
		}
		if idx, exists := noteIdx[c.note.Path]; exists {
			if len(orderedNotes[idx].MatchedChunks) < 3 {
				orderedNotes[idx].MatchedChunks = append(orderedNotes[idx].MatchedChunks, mc)
			}
			continue
		}
		n := c.note
		n.Tags = decodeStringArray(c.tagsJSON)
		n.Aliases = decodeStringArray(c.aliasesJSON)
		n.Sources = decodeStringArray(c.sourcesJSON)
		n.Reviewed = c.reviewedInt != 0
		n.Snippet = formatChunkSnippet(c.headingPath, c.startLine, c.endLine, mc.Snippet)
		n.IncomingLinkCount = inc[n.Path]
		n.OutgoingLinkCount = out[n.Path]
		n.MatchedChunks = []MatchedChunk{mc}
		noteIdx[n.Path] = len(orderedNotes)
		orderedNotes = append(orderedNotes, n)
	}

	total := len(orderedNotes)
	items := orderedNotes
	if items == nil {
		items = []NoteRecord{}
	} else if len(items) > limit {
		items = items[:limit]
	}

	var passages []MatchedChunk
	if mode == "passages" || mode == "hybrid" {
		capN := limit
		if len(allChunks) < capN {
			capN = len(allChunks)
		}
		passages = make([]MatchedChunk, 0, capN)
		for i := 0; i < capN; i++ {
			c := allChunks[i]
			snippetQuery := trimmed
			if c.hop == 2 && len(c.viaTerms) > 0 && c.viaTerms[0] != "[[wikilink]]" {
				snippetQuery = c.viaTerms[0]
			}
			passages = append(passages, MatchedChunk{
				ChunkID:     c.chunkID,
				Path:        c.note.Path,
				HeadingPath: c.headingPath,
				StartLine:   c.startLine,
				EndLine:     c.endLine,
				Snippet:     makeSnippet(c.content, snippetQuery, c.note.Title),
				Score:       c.normScore,
				Hop:         c.hop,
				ViaTerms:    c.viaTerms,
			})
		}
	}

	return SearchResponse{
		OK:             true,
		Query:          trimmed,
		TotalMatched:   total,
		Items:          items,
		Hops:           2,
		Mode:           mode,
		ActivatedTerms: activatedTerms,
		Passages:       passages,
	}
}

func (s *Store) fetchHop1FTSLocked(ftsQuery string, baseConds []string, baseArgs []any, limit int) []scoredChunkRow {
	conds := append([]string{"note_chunks_fts MATCH ?"}, baseConds...)
	args := append([]any{ftsQuery}, baseArgs...)
	args = append(args, limit)
	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes,
		c.chunk_id, c.ordinal, c.heading_path, c.start_line, c.end_line, c.content,
		bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) AS score_rank
		FROM note_chunks_fts f
		JOIN note_chunks c ON c.chunk_id = f.chunk_id
		JOIN notes n ON n.path = c.path
		WHERE ` + strings.Join(conds, " AND ") + `
		ORDER BY score_rank ASC, n.mtime_ms DESC, c.ordinal ASC
		LIMIT ?;`
	return s.scanScoredChunksLocked(querySQL, args, true)
}

func (s *Store) fetchHop1LikeLocked(trimmed string, baseConds []string, baseArgs []any, limit int) []scoredChunkRow {
	pat := "%" + store.EscapeLikePattern(trimmed) + "%"
	conds := append([]string{`(c.content LIKE ? ESCAPE '\' OR c.heading_path LIKE ? ESCAPE '\' OR n.title LIKE ? ESCAPE '\' OR n.aliases_json LIKE ? ESCAPE '\' OR n.tags_json LIKE ? ESCAPE '\')`}, baseConds...)
	args := append([]any{pat, pat, pat, pat, pat}, baseArgs...)
	args = append(args, limit)
	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes,
		c.chunk_id, c.ordinal, c.heading_path, c.start_line, c.end_line, c.content,
		-1.0 AS score_rank
		FROM note_chunks c
		JOIN notes n ON n.path = c.path
		WHERE ` + strings.Join(conds, " AND ") + `
		ORDER BY n.mtime_ms DESC, c.ordinal ASC
		LIMIT ?;`
	return s.scanScoredChunksLocked(querySQL, args, false)
}

func (s *Store) fetchHop2FTSLocked(orExpr string, baseConds []string, baseArgs []any, excludeIDs map[string]bool, limit int) []scoredChunkRow {
	conds := append([]string{"note_chunks_fts MATCH ?"}, baseConds...)
	args := append([]any{orExpr}, baseArgs...)
	if len(excludeIDs) > 0 {
		placeholders := make([]string, 0, len(excludeIDs))
		for id := range excludeIDs {
			placeholders = append(placeholders, "?")
			args = append(args, id)
		}
		conds = append(conds, "c.chunk_id NOT IN ("+strings.Join(placeholders, ",")+")")
	}
	args = append(args, limit)
	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes,
		c.chunk_id, c.ordinal, c.heading_path, c.start_line, c.end_line, c.content,
		bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) AS score_rank
		FROM note_chunks_fts f
		JOIN note_chunks c ON c.chunk_id = f.chunk_id
		JOIN notes n ON n.path = c.path
		WHERE ` + strings.Join(conds, " AND ") + `
		ORDER BY score_rank ASC, n.mtime_ms DESC, c.ordinal ASC
		LIMIT ?;`
	return s.scanScoredChunksLocked(querySQL, args, true)
}

func (s *Store) scanScoredChunksLocked(querySQL string, args []any, negateBM25 bool) []scoredChunkRow {
	rows, err := s.db.Query(querySQL, args...)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []scoredChunkRow
	for rows.Next() {
		var r scoredChunkRow
		var bm25Val float64
		if err := rows.Scan(
			&r.note.Path, &r.note.Title, &r.note.Layer, &r.note.NoteType,
			&r.tagsJSON, &r.aliasesJSON, &r.note.Confidence, &r.reviewedInt,
			&r.note.Created, &r.note.Updated, &r.sourcesJSON,
			&r.note.LineCount, &r.note.MtimeMs, &r.note.SizeBytes,
			&r.chunkID, &r.ordinal, &r.headingPath, &r.startLine, &r.endLine, &r.content,
			&bm25Val,
		); err != nil {
			continue
		}
		score := bm25Val
		if negateBM25 {
			score = -bm25Val
		}
		if math.IsNaN(score) || math.IsInf(score, 0) {
			score = 0
		}
		r.lexicalScore = score
		out = append(out, r)
	}
	return out
}

type linkEdge struct {
	anchorPath   string
	neighborPath string
}

func (s *Store) fetchBidirectionalNeighborsLocked(anchorPaths []string) []linkEdge {
	if len(anchorPaths) == 0 {
		return nil
	}
	placeholders := make([]string, len(anchorPaths))
	args := make([]any, 0, len(anchorPaths)*2)
	for i, p := range anchorPaths {
		placeholders[i] = "?"
		args = append(args, p)
	}
	for _, p := range anchorPaths {
		args = append(args, p)
	}
	inList := strings.Join(placeholders, ",")
	rows, err := s.db.Query(`
		SELECT source_path, resolved_path
		FROM note_links
		WHERE exists_flag = 1 AND resolved_path IS NOT NULL AND resolved_path != ''
		  AND (source_path IN (`+inList+`) OR resolved_path IN (`+inList+`));
	`, args...)
	if err != nil {
		return nil
	}
	defer rows.Close()
	anchorSet := make(map[string]bool, len(anchorPaths))
	for _, p := range anchorPaths {
		anchorSet[p] = true
	}
	var edges []linkEdge
	for rows.Next() {
		var src, dst string
		if err := rows.Scan(&src, &dst); err != nil {
			continue
		}
		if anchorSet[src] && dst != src {
			edges = append(edges, linkEdge{anchorPath: src, neighborPath: dst})
		}
		if anchorSet[dst] && src != dst {
			edges = append(edges, linkEdge{anchorPath: dst, neighborPath: src})
		}
	}
	return edges
}

func (s *Store) fetchNeighborChunksLocked(paths []string, baseConds []string, baseArgs []any, queryTerms []string) []scoredChunkRow {
	if len(paths) == 0 {
		return nil
	}
	placeholders := make([]string, len(paths))
	args := make([]any, 0, len(paths)+len(baseArgs))
	for i, p := range paths {
		placeholders[i] = "?"
		args = append(args, p)
	}
	conds := append([]string{"c.path IN (" + strings.Join(placeholders, ",") + ")"}, baseConds...)
	args = append(args, baseArgs...)
	querySQL := `SELECT n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
		n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes,
		c.chunk_id, c.ordinal, c.heading_path, c.start_line, c.end_line, c.content,
		0.0 AS score_rank
		FROM note_chunks c
		JOIN notes n ON n.path = c.path
		WHERE ` + strings.Join(conds, " AND ") + `
		ORDER BY c.path ASC, c.ordinal ASC;`
	rows := s.scanScoredChunksLocked(querySQL, args, false)
	if len(rows) == 0 {
		return nil
	}
	byPath := map[string]scoredChunkRow{}
	hasQueryMatch := map[string]bool{}
	for _, r := range rows {
		matches := contentMatchesAnyTerm(r.content, queryTerms) || headingMatchesAnyTerm(r.headingPath, queryTerms)
		if _, exists := byPath[r.note.Path]; !exists {
			byPath[r.note.Path] = r
			hasQueryMatch[r.note.Path] = matches
			continue
		}
		if matches && !hasQueryMatch[r.note.Path] {
			byPath[r.note.Path] = r
			hasQueryMatch[r.note.Path] = true
		}
	}
	out := make([]scoredChunkRow, 0, len(byPath))
	for _, p := range paths {
		if r, ok := byPath[p]; ok {
			out = append(out, r)
		}
	}
	return out
}

func (s *Store) lookupVocabDocCountsLocked(terms []string) map[string]int {
	counts := make(map[string]int, len(terms))
	const batchSize = 400
	for start := 0; start < len(terms); start += batchSize {
		end := start + batchSize
		if end > len(terms) {
			end = len(terms)
		}
		batch := terms[start:end]
		placeholders := make([]string, len(batch))
		args := make([]any, len(batch))
		for i, t := range batch {
			placeholders[i] = "?"
			args[i] = t
		}
		rows, err := s.db.Query(`SELECT term, doc FROM note_chunks_vocab WHERE term IN (`+strings.Join(placeholders, ",")+`);`, args...)
		if err != nil {
			continue
		}
		for rows.Next() {
			var term string
			var doc int
			if rows.Scan(&term, &doc) == nil {
				counts[term] = doc
			}
		}
		_ = rows.Close()
	}
	return counts
}

func extractQueryLowerTerms(query string) []string {
	seen := map[string]bool{}
	var out []string
	for _, tok := range strings.Fields(store.TokenizeForMemoryFTS(query)) {
		for _, sub := range splitUnicode61Tokens(tok) {
			if seen[sub] {
				continue
			}
			seen[sub] = true
			out = append(out, sub)
		}
	}
	return out
}

// splitUnicode61Tokens mirrors SQLite FTS5's default unicode61 tokenizer:
// underscores and punctuation are separators; CJK runs emit overlapping bigrams.
func splitUnicode61Tokens(text string) []string {
	var out []string
	var cjkBuf []rune
	var wordBuf []rune

	flushCJK := func() {
		if len(cjkBuf) == 0 {
			return
		}
		if len(cjkBuf) == 1 {
			out = append(out, string(cjkBuf))
		} else {
			for i := 0; i < len(cjkBuf)-1; i++ {
				out = append(out, string(cjkBuf[i:i+2]))
			}
		}
		cjkBuf = cjkBuf[:0]
	}

	flushWord := func() {
		if len(wordBuf) == 0 {
			return
		}
		out = append(out, strings.ToLower(string(wordBuf)))
		wordBuf = wordBuf[:0]
	}

	for _, r := range text {
		switch {
		case isMemoryCJKRune(r):
			flushWord()
			cjkBuf = append(cjkBuf, r)
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			flushCJK()
			wordBuf = append(wordBuf, r)
		default:
			flushCJK()
			flushWord()
		}
	}
	flushCJK()
	flushWord()
	return out
}

func isMemoryCJKRune(r rune) bool {
	return (r >= 0x4E00 && r <= 0x9FFF) ||
		(r >= 0x3400 && r <= 0x4DBF) ||
		(r >= 0x3040 && r <= 0x309F) ||
		(r >= 0x30A0 && r <= 0x30FF) ||
		(r >= 0xAC00 && r <= 0xD7AF)
}

func extractAnchorCandidateTerms(content string, queryTerms []string, querySet map[string]bool) map[string]bool {
	target := isolateHitSentences(content, queryTerms)
	if strings.TrimSpace(target) == "" {
		target = content
	}
	out := map[string]bool{}
	for _, tok := range splitUnicode61Tokens(target) {
		if querySet[tok] || sag2Stopwords[tok] {
			continue
		}
		if utf8.RuneCountInString(tok) < 2 {
			continue
		}
		allDigits := true
		for _, r := range tok {
			if !unicode.IsDigit(r) {
				allDigits = false
				break
			}
		}
		if allDigits {
			continue
		}
		out[tok] = true
	}
	return out
}

func isolateHitSentences(content string, queryTerms []string) string {
	if len(queryTerms) == 0 || content == "" {
		return content
	}
	var cur []rune
	var sentences []string
	flush := func() {
		s := strings.TrimSpace(string(cur))
		if s != "" {
			sentences = append(sentences, s)
		}
		cur = cur[:0]
	}
	for _, r := range content {
		cur = append(cur, r)
		if r == '\n' || r == '。' || r == '！' || r == '？' || r == '；' || r == ';' || r == '!' || r == '?' {
			flush()
		}
	}
	flush()
	if len(sentences) == 0 {
		return content
	}
	var hit []string
	for _, s := range sentences {
		if contentMatchesAnyTerm(s, queryTerms) {
			hit = append(hit, s)
		}
	}
	if len(hit) == 0 {
		return content
	}
	return strings.Join(hit, " ")
}

func headingMatchesAnyTerm(heading string, queryTerms []string) bool {
	if heading == "" || len(queryTerms) == 0 {
		return false
	}
	low := strings.ToLower(heading)
	for _, qt := range queryTerms {
		if qt != "" && strings.Contains(low, qt) {
			return true
		}
	}
	return false
}

func contentMatchesAnyTerm(content string, queryTerms []string) bool {
	if content == "" || len(queryTerms) == 0 {
		return false
	}
	low := strings.ToLower(content)
	for _, qt := range queryTerms {
		if qt != "" && strings.Contains(low, qt) {
			return true
		}
	}
	return false
}

func findMatchedTermsInChunk(c scoredChunkRow, activatedTerms []string) []string {
	if len(activatedTerms) == 0 {
		return nil
	}
	combined := c.note.Title + " " + c.headingPath + " " +
		strings.Join(decodeStringArray(c.aliasesJSON), " ") + " " +
		strings.Join(decodeStringArray(c.tagsJSON), " ") + " " +
		c.content
	tokSet := map[string]bool{}
	for _, tok := range splitUnicode61Tokens(store.TokenizeForMemoryFTS(combined)) {
		tokSet[tok] = true
	}
	var matched []string
	for _, t := range activatedTerms {
		if tokSet[t] {
			matched = append(matched, t)
		}
	}
	return matched
}
