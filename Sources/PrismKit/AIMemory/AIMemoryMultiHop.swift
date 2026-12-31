// SPDX-License-Identifier: MIT

import Foundation
import SQLite3

extension AIMemoryStore {
    enum AIMemoryMultiHopConfig {
        static let hop1TopKChunks = 40
        static let anchorTopK = 6
        static let anchorHeadingBonus = 0.25
        static let hop2MaxActivatedTerms = 8
        static let hop2TopKChunks = 30
        static let hop2DFMin = 2
        static let hop2DFMaxRatio = 0.20
        static let hop2DFMaxFloor = 3
        static let fusionHop2Weight = 0.70
        static let fusionParentWeight = 0.25
        static let fusionViaBonus = 0.05
        static let fusionViaCap = 3
        static let vocabBatchSize = 400
    }

    private struct MultiHopChunkCandidate {
        let chunkID: String
        let path: String
        let headingPath: String
        let startLine: Int
        let endLine: Int
        let ordinal: Int
        let content: String
        var lexicalScore: Double
        var normScore: Double
        var parentScore: Double
        var hop: Int
        var viaTerms: [String]
        var note: AIMemoryNoteRecord
    }

    static func normalizeSearchMode(_ raw: String?) -> String {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "passage", "passages":
            return "passages"
        case "hybrid":
            return "hybrid"
        default:
            return "notes"
        }
    }

    static func normalizeRerankMode(_ raw: String?) -> String {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off", "false", "0", "no":
            return "off"
        default:
            return "auto"
        }
    }

    /// Dual-track two-hop retrieval over `note_chunks_fts` (BM25 anchors), `note_links` (Track A),
    /// and `note_chunks_vocab` (Track B IDF-weighted implicit entity bridging).
    /// Must be invoked while holding `lock`.
    func searchNotesMultiHopLocked(
        query: String,
        layer: String?,
        noteType: String?,
        tag: String?,
        reviewed: Bool?,
        limit: Int,
        mode: String,
        linkCounts: (incoming: [String: Int], outgoing: [String: Int]),
        captureTopChunksForRerank: Bool = false
    ) -> (response: AIMemorySearchResponse, rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)]) {
        let normalizedMode = Self.normalizeSearchMode(mode)
        let wantsPassages = (normalizedMode == "passages" || normalizedMode == "hybrid")
        let safeLimit = max(1, min(limit, 200))

        var filterConditions: [String] = []
        var filterStrings: [String] = []
        var filterInts: [Int64] = []
        appendStructuredFilters(
            layer: layer,
            noteType: noteType,
            tag: tag,
            reviewed: reviewed,
            conditions: &filterConditions,
            strings: &filterStrings,
            ints: &filterInts
        )

        let queryTerms = Self.extractSearchQueryTerms(query)
        let useLikeFallback = AISessionStore.containsSingleCharCJKToken(query)
        let ftsQuery = AISessionStore.buildFTSMatchQuery(query)
        let useFTS = !useLikeFallback && !ftsQuery.isEmpty

        // Step 1: Hop 1 chunk candidates (Top 40).
        var hop1 = fetchHop1ChunksLocked(
            query: query,
            ftsQuery: ftsQuery,
            useFTS: useFTS,
            filterConditions: filterConditions,
            filterStrings: filterStrings,
            filterInts: filterInts,
            linkCounts: linkCounts
        )

        guard !hop1.isEmpty else {
            return (AIMemorySearchResponse(
                ok: true,
                query: query,
                totalMatched: 0,
                items: [],
                hops: 2,
                mode: normalizedMode,
                activatedTerms: nil,
                passages: wantsPassages ? [] : nil
            ), [])
        }

        // Step 2: Normalize Hop 1 scores + Heading hit bonus (+0.25) -> Top 6 Anchors.
        let maxHop1Lex = max(hop1.map(\.lexicalScore).max() ?? 1.0, 1e-9)
        for i in hop1.indices {
            let baseNorm = max(0.0, hop1[i].lexicalScore) / maxHop1Lex
            let headingLower = hop1[i].headingPath.lowercased()
            let hasHeadingHit = !headingLower.isEmpty && queryTerms.contains { headingLower.contains($0) }
            hop1[i].normScore = baseNorm + (hasHeadingHit ? AIMemoryMultiHopConfig.anchorHeadingBonus : 0.0)
        }
        hop1.sort {
            if $0.normScore != $1.normScore { return $0.normScore > $1.normScore }
            if $0.lexicalScore != $1.lexicalScore { return $0.lexicalScore > $1.lexicalScore }
            return $0.chunkID < $1.chunkID
        }

        let anchors = Array(hop1.prefix(AIMemoryMultiHopConfig.anchorTopK))
        let anchorPaths = Set(anchors.map(\.path))
        let visitedChunkIDs = Set(hop1.map(\.chunkID))

        var hop2ByChunkID: [String: MultiHopChunkCandidate] = [:]

        // Step 3: Track A — Explicit bidirectional [[wikilink]] neighbors via note_links.
        expandTrackAWikilinksLocked(
            anchors: anchors,
            excludedPaths: anchorPaths,
            query: query,
            queryTerms: queryTerms,
            filterConditions: filterConditions,
            filterStrings: filterStrings,
            filterInts: filterInts,
            linkCounts: linkCounts,
            into: &hop2ByChunkID
        )

        // Step 4: Track B — Implicit vocab IDF bridge via note_chunks_vocab.
        let activatedTerms = expandTrackBVocabBridgeLocked(
            anchors: anchors,
            visitedChunkIDs: visitedChunkIDs,
            query: query,
            queryTerms: queryTerms,
            filterConditions: filterConditions,
            filterStrings: filterStrings,
            filterInts: filterInts,
            linkCounts: linkCounts,
            into: &hop2ByChunkID
        )

        // Step 5: Unified Hop 2 fusion scoring & merge with Hop 1.
        var hop2 = Array(hop2ByChunkID.values)
        if !hop2.isEmpty {
            let maxHop2Lex = max(
                hop2.filter { !$0.viaTerms.elementsEqual(["[[wikilink]]"]) }.map(\.lexicalScore).max() ?? 1.0,
                1e-9
            )
            for i in hop2.indices {
                let isPureWikilink = hop2[i].viaTerms.count == 1 && hop2[i].viaTerms[0] == "[[wikilink]]"
                let hop2Norm = isPureWikilink ? 1.0 : min(1.0, max(0.0, hop2[i].lexicalScore) / maxHop2Lex)
                let viaCount = min(AIMemoryMultiHopConfig.fusionViaCap, hop2[i].viaTerms.count)
                hop2[i].normScore =
                    AIMemoryMultiHopConfig.fusionHop2Weight * hop2Norm
                    + AIMemoryMultiHopConfig.fusionParentWeight * hop2[i].parentScore
                    + AIMemoryMultiHopConfig.fusionViaBonus * Double(viaCount)
            }
        }

        var merged = hop1 + hop2
        merged.sort {
            if $0.normScore != $1.normScore { return $0.normScore > $1.normScore }
            if $0.hop != $1.hop { return $0.hop < $1.hop }
            if $0.ordinal != $1.ordinal { return $0.ordinal < $1.ordinal }
            return $0.path < $1.path
        }

        // Aggregate by note path while collecting flat passages list.
        var orderedPaths: [String] = []
        var notesByPath: [String: AIMemoryNoteRecord] = [:]
        var matchedByPath: [String: [AIMemoryMatchedChunk]] = [:]
        var allPassages: [AIMemoryMatchedChunk] = []
        allPassages.reserveCapacity(merged.count)
        var rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)] = []
        if captureTopChunksForRerank {
            rerankPool.reserveCapacity(min(AIMemoryReranker.maxCandidates, merged.count))
        }

        var seenChunkIDs: Set<String> = []
        for candidate in merged {
            guard seenChunkIDs.insert(candidate.chunkID).inserted else { continue }
            let excerptQuery = (candidate.hop == 2 && !candidate.viaTerms.isEmpty && candidate.viaTerms.first != "[[wikilink]]")
                ? (candidate.viaTerms.first ?? query)
                : query
            let excerpt = makeSnippet(body: candidate.content, query: excerptQuery, fallbackTitle: candidate.note.title)
            let matched = AIMemoryMatchedChunk(
                chunkID: candidate.chunkID,
                path: candidate.path,
                headingPath: candidate.headingPath,
                startLine: candidate.startLine,
                endLine: candidate.endLine,
                snippet: excerpt,
                score: candidate.normScore,
                hop: candidate.hop,
                viaTerms: (candidate.hop == 2 && !candidate.viaTerms.isEmpty) ? candidate.viaTerms : nil
            )
            allPassages.append(matched)
            if captureTopChunksForRerank && rerankPool.count < AIMemoryReranker.maxCandidates {
                rerankPool.append((matched, candidate.note))
            }

            if notesByPath[candidate.path] == nil {
                var note = candidate.note
                note.snippet = formatChunkSnippet(
                    headingPath: candidate.headingPath,
                    startLine: candidate.startLine,
                    endLine: candidate.endLine,
                    excerpt: excerpt
                )
                orderedPaths.append(candidate.path)
                notesByPath[candidate.path] = note
                matchedByPath[candidate.path] = [matched]
            } else if (matchedByPath[candidate.path]?.count ?? 0) < 3 {
                matchedByPath[candidate.path, default: []].append(matched)
            }
        }

        let total = orderedPaths.count
        let items = orderedPaths.prefix(safeLimit).compactMap { path -> AIMemoryNoteRecord? in
            guard var note = notesByPath[path] else { return nil }
            note.matchedChunks = matchedByPath[path]
            return note
        }

        let response = AIMemorySearchResponse(
            ok: true,
            query: query,
            totalMatched: total,
            items: items,
            hops: 2,
            mode: normalizedMode,
            activatedTerms: activatedTerms.isEmpty ? nil : activatedTerms,
            passages: wantsPassages ? Array(allPassages.prefix(safeLimit)) : nil
        )
        return (response, rerankPool)
    }

    /// Reranks up to `AIMemoryReranker.maxCandidates` chunks using an external reranker outside SQLite lock.
    /// Silently returns `baseResponse` unchanged if reranking fails, times out, or produces no scores.
    func applyRerankIfPossible(
        query: String,
        baseResponse: AIMemorySearchResponse,
        rerankPool: [(chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)],
        limit: Int,
        mode: String,
        settings: AIMemoryRerankSettings,
        reranker: AIMemoryReranker
    ) -> AIMemorySearchResponse {
        guard !rerankPool.isEmpty, settings.isActive else {
            return baseResponse
        }
        let documents = rerankPool.map { entry in
            var parts: [String] = []
            if !entry.note.title.isEmpty { parts.append(entry.note.title) }
            if !entry.chunk.headingPath.isEmpty { parts.append(entry.chunk.headingPath) }
            if !entry.chunk.snippet.isEmpty { parts.append(entry.chunk.snippet) }
            return parts.joined(separator: "\n")
        }
        guard let rerankScores = reranker.rerank(query: query, documents: documents, settings: settings),
              !rerankScores.isEmpty else {
            return baseResponse
        }

        let maxPhase2 = max(rerankPool.map { max(0.0, $0.chunk.score) }.max() ?? 1.0, 1e-9)
        let rrValues = rerankScores.values
        let allInUnitInterval = rrValues.allSatisfy { $0 >= 0.0 && $0 <= 1.0 }
        let minRR = rrValues.min() ?? 0.0
        let maxRR = rrValues.max() ?? 1.0
        let rrSpan = maxRR - minRR

        let scoredEntries: [(order: Int, fusedScore: Double, chunk: AIMemoryMatchedChunk, note: AIMemoryNoteRecord)] =
            rerankPool.enumerated().map { idx, entry in
                let p2Norm = min(1.0, max(0.0, entry.chunk.score) / maxPhase2)
                var updatedChunk = entry.chunk
                let fused: Double
                if let rawRR = rerankScores[idx] {
                    let rrNorm: Double
                    if allInUnitInterval {
                        rrNorm = rawRR
                    } else if rrSpan > 1e-9 {
                        rrNorm = (rawRR - minRR) / rrSpan
                    } else {
                        rrNorm = 1.0
                    }
                    fused = 0.65 * rrNorm + 0.35 * p2Norm
                } else {
                    fused = 0.35 * p2Norm
                }
                updatedChunk.score = fused
                return (idx, fused, updatedChunk, entry.note)
            }.sorted {
                if abs($0.fusedScore - $1.fusedScore) > 1e-12 {
                    return $0.fusedScore > $1.fusedScore
                }
                return $0.order < $1.order
            }

        let wantsPassages = (mode == "passages" || mode == "hybrid")
        let rerankedChunkIDs = Set(rerankPool.map(\.chunk.chunkID))
        var orderedPaths: [String] = []
        var notesByPath: [String: AIMemoryNoteRecord] = [:]
        var matchedByPath: [String: [AIMemoryMatchedChunk]] = [:]
        var passages: [AIMemoryMatchedChunk] = []
        passages.reserveCapacity(max(scoredEntries.count, baseResponse.passages?.count ?? 0))

        for entry in scoredEntries {
            passages.append(entry.chunk)
            let p = entry.chunk.path
            if notesByPath[p] == nil {
                var note = entry.note
                note.snippet = formatChunkSnippet(
                    headingPath: entry.chunk.headingPath,
                    startLine: entry.chunk.startLine,
                    endLine: entry.chunk.endLine,
                    excerpt: entry.chunk.snippet
                )
                orderedPaths.append(p)
                notesByPath[p] = note
                matchedByPath[p] = [entry.chunk]
            } else if (matchedByPath[p]?.count ?? 0) < 3 {
                matchedByPath[p, default: []].append(entry.chunk)
            }
        }

        // Scale and append tail passages (> 24) so scores remain monotonically non-increasing.
        if wantsPassages, let basePassages = baseResponse.passages {
            for var tailPassage in basePassages where !rerankedChunkIDs.contains(tailPassage.chunkID) {
                tailPassage.score = 0.35 * min(1.0, max(0.0, tailPassage.score) / maxPhase2)
                passages.append(tailPassage)
            }
        }

        // Preserve any tail notes from baseResponse beyond the Top 24 rerank pool with scaled scores.
        for tailNote in baseResponse.items where notesByPath[tailNote.path] == nil {
            orderedPaths.append(tailNote.path)
            notesByPath[tailNote.path] = tailNote
            if let chunks = tailNote.matchedChunks {
                matchedByPath[tailNote.path] = chunks.map { ch in
                    var scaled = ch
                    scaled.score = 0.35 * min(1.0, max(0.0, ch.score) / maxPhase2)
                    return scaled
                }
            }
        }

        let items = orderedPaths.prefix(limit).compactMap { path -> AIMemoryNoteRecord? in
            guard var note = notesByPath[path] else { return nil }
            note.matchedChunks = matchedByPath[path]
            return note
        }

        var updated = baseResponse
        updated.items = items
        updated.passages = wantsPassages ? Array(passages.prefix(limit)) : nil
        return updated
    }

    // MARK: - Structured Filter Helper

    func appendStructuredFilters(
        layer: String?,
        noteType: String?,
        tag: String?,
        reviewed: Bool?,
        conditions: inout [String],
        strings: inout [String],
        ints: inout [Int64]
    ) {
        if let layer, !layer.isEmpty, layer.lowercased() != "all" {
            conditions.append("LOWER(n.layer) = LOWER(?)")
            strings.append(layer)
        }
        if let noteType, !noteType.isEmpty {
            conditions.append("LOWER(n.note_type) = LOWER(?)")
            strings.append(noteType)
        }
        if let tag, !tag.isEmpty {
            let escapedTag = AISessionStore.escapeLikePattern(tag)
            conditions.append("LOWER(n.tags_json) LIKE LOWER(?) ESCAPE '\\'")
            strings.append("%\"\(escapedTag)\"%")
        }
        if let reviewed {
            conditions.append("n.reviewed = ?")
            ints.append(reviewed ? 1 : 0)
        }
    }

    // MARK: - Hop 1 Fetch

    private func fetchHop1ChunksLocked(
        query: String,
        ftsQuery: String,
        useFTS: Bool,
        filterConditions: [String],
        filterStrings: [String],
        filterInts: [Int64],
        linkCounts: (incoming: [String: Int], outgoing: [String: Int])
    ) -> [MultiHopChunkCandidate] {
        var results: [MultiHopChunkCandidate] = []
        if useFTS {
            let allConds = ["note_chunks_fts MATCH ?"] + filterConditions
            let allStrings = [ftsQuery] + filterStrings
            let sql = """
            SELECT c.chunk_id, c.path, c.heading_path, c.start_line, c.end_line, c.ordinal, c.content,
                   bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0),
                   n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
                   n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
            FROM note_chunks_fts
            JOIN note_chunks c ON c.chunk_id = note_chunks_fts.chunk_id
            JOIN notes n ON n.path = c.path
            WHERE \(allConds.joined(separator: " AND "))
            ORDER BY bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) ASC, n.mtime_ms DESC, c.ordinal ASC
            LIMIT \(AIMemoryMultiHopConfig.hop1TopKChunks);
            """
            try? withStatement(sql) { stmt in
                var bindIdx: Int32 = 1
                for s in allStrings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                for v in filterInts { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let note = decodeNoteRow(stmt, query: query, includeBody: false, linkCounts: linkCounts, columnOffset: 8)
                    let score = -sqlite3_column_double(stmt, 7)
                    results.append(MultiHopChunkCandidate(
                        chunkID: colString(stmt, 0),
                        path: colString(stmt, 1),
                        headingPath: colString(stmt, 2),
                        startLine: Int(sqlite3_column_int(stmt, 3)),
                        endLine: Int(sqlite3_column_int(stmt, 4)),
                        ordinal: Int(sqlite3_column_int(stmt, 5)),
                        content: colString(stmt, 6),
                        lexicalScore: score,
                        normScore: 0,
                        parentScore: 0,
                        hop: 1,
                        viaTerms: [],
                        note: note
                    ))
                }
            }
        } else {
            let escaped = AISessionStore.escapeLikePattern(query)
            let pat = "%\(escaped)%"
            let likeCond = "(c.content LIKE ? ESCAPE '\\' OR c.heading_path LIKE ? ESCAPE '\\' OR n.title LIKE ? ESCAPE '\\' OR n.aliases_json LIKE ? ESCAPE '\\' OR n.tags_json LIKE ? ESCAPE '\\')"
            let allConds = [likeCond] + filterConditions
            let allStrings = [pat, pat, pat, pat, pat] + filterStrings
            let sql = """
            SELECT c.chunk_id, c.path, c.heading_path, c.start_line, c.end_line, c.ordinal, c.content,
                   n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
                   n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
            FROM note_chunks c
            JOIN notes n ON n.path = c.path
            WHERE \(allConds.joined(separator: " AND "))
            ORDER BY n.mtime_ms DESC, c.ordinal ASC
            LIMIT \(AIMemoryMultiHopConfig.hop1TopKChunks);
            """
            try? withStatement(sql) { stmt in
                var bindIdx: Int32 = 1
                for s in allStrings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                for v in filterInts { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let note = decodeNoteRow(stmt, query: query, includeBody: false, linkCounts: linkCounts, columnOffset: 7)
                    results.append(MultiHopChunkCandidate(
                        chunkID: colString(stmt, 0),
                        path: colString(stmt, 1),
                        headingPath: colString(stmt, 2),
                        startLine: Int(sqlite3_column_int(stmt, 3)),
                        endLine: Int(sqlite3_column_int(stmt, 4)),
                        ordinal: Int(sqlite3_column_int(stmt, 5)),
                        content: colString(stmt, 6),
                        lexicalScore: 1.0,
                        normScore: 0,
                        parentScore: 0,
                        hop: 1,
                        viaTerms: [],
                        note: note
                    ))
                }
            }
        }
        return results
    }

    // MARK: - Track A: Explicit Wikilinks

    private func expandTrackAWikilinksLocked(
        anchors: [MultiHopChunkCandidate],
        excludedPaths: Set<String>,
        query: String,
        queryTerms: Set<String>,
        filterConditions: [String],
        filterStrings: [String],
        filterInts: [Int64],
        linkCounts: (incoming: [String: Int], outgoing: [String: Int]),
        into hop2ByChunkID: inout [String: MultiHopChunkCandidate]
    ) {
        var neighborParentScore: [String: Double] = [:]
        var anchorBestScore: [String: Double] = [:]
        for anchor in anchors {
            anchorBestScore[anchor.path] = max(anchorBestScore[anchor.path] ?? 0, anchor.normScore)
        }

        for (anchorPath, parentScore) in anchorBestScore {
            try? withStatement("""
            SELECT DISTINCT CASE
                WHEN source_path = ? AND resolved_path IS NOT NULL AND exists_flag = 1 THEN resolved_path
                WHEN resolved_path = ? AND exists_flag = 1 THEN source_path
            END AS neighbor_path
            FROM note_links
            WHERE (source_path = ? AND resolved_path IS NOT NULL AND exists_flag = 1)
               OR (resolved_path = ? AND exists_flag = 1);
            """) { stmt in
                bindText(stmt, 1, anchorPath)
                bindText(stmt, 2, anchorPath)
                bindText(stmt, 3, anchorPath)
                bindText(stmt, 4, anchorPath)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let neighbor = colOptionalString(stmt, 0),
                          !neighbor.isEmpty,
                          !excludedPaths.contains(neighbor) else { continue }
                    neighborParentScore[neighbor] = max(neighborParentScore[neighbor] ?? 0, parentScore)
                }
            }
        }

        guard !neighborParentScore.isEmpty else { return }

        let allConds = ["c.path = ?"] + filterConditions
        let sql = """
        SELECT c.chunk_id, c.path, c.heading_path, c.start_line, c.end_line, c.ordinal, c.content,
               n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
               n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
        FROM note_chunks c
        JOIN notes n ON n.path = c.path
        WHERE \(allConds.joined(separator: " AND "))
        ORDER BY c.ordinal ASC;
        """

        for neighborPath in neighborParentScore.keys.sorted() {
            let parentScore = neighborParentScore[neighborPath] ?? 0
            var firstChunk: MultiHopChunkCandidate? = nil
            var matchingChunk: MultiHopChunkCandidate? = nil

            try? withStatement(sql) { stmt in
                var bindIdx: Int32 = 1
                bindText(stmt, bindIdx, neighborPath)
                bindIdx += 1
                for s in filterStrings { bindText(stmt, bindIdx, s); bindIdx += 1 }
                for v in filterInts { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let note = decodeNoteRow(stmt, query: query, includeBody: false, linkCounts: linkCounts, columnOffset: 7)
                    let content = colString(stmt, 6)
                    let headingPath = colString(stmt, 2)
                    let candidate = MultiHopChunkCandidate(
                        chunkID: colString(stmt, 0),
                        path: colString(stmt, 1),
                        headingPath: headingPath,
                        startLine: Int(sqlite3_column_int(stmt, 3)),
                        endLine: Int(sqlite3_column_int(stmt, 4)),
                        ordinal: Int(sqlite3_column_int(stmt, 5)),
                        content: content,
                        lexicalScore: 1.0,
                        normScore: 0,
                        parentScore: parentScore,
                        hop: 2,
                        viaTerms: ["[[wikilink]]"],
                        note: note
                    )
                    if firstChunk == nil {
                        firstChunk = candidate
                    }
                    if matchingChunk == nil && !queryTerms.isEmpty {
                        let lower = (headingPath + " " + content).lowercased()
                        if queryTerms.contains(where: { lower.contains($0) }) {
                            matchingChunk = candidate
                        }
                    }
                }
            }

            if let chosen = matchingChunk ?? firstChunk {
                Self.mergeHop2Candidate(chosen, into: &hop2ByChunkID)
            }
        }
    }

    // MARK: - Track B: Implicit Vocab IDF Bridge

    private func expandTrackBVocabBridgeLocked(
        anchors: [MultiHopChunkCandidate],
        visitedChunkIDs: Set<String>,
        query: String,
        queryTerms: Set<String>,
        filterConditions: [String],
        filterStrings: [String],
        filterInts: [Int64],
        linkCounts: (incoming: [String: Int], outgoing: [String: Int]),
        into hop2ByChunkID: inout [String: MultiHopChunkCandidate]
    ) -> [String] {
        var totalChunks = 0
        try? withStatement("SELECT COUNT(*) FROM note_chunks;") { stmt in
            if sqlite3_step(stmt) == SQLITE_ROW {
                totalChunks = Int(sqlite3_column_int64(stmt, 0))
            }
        }
        guard totalChunks >= AIMemoryMultiHopConfig.hop2DFMin else { return [] }

        let dfMin = AIMemoryMultiHopConfig.hop2DFMin
        let dfMax = max(
            AIMemoryMultiHopConfig.hop2DFMaxFloor,
            Int(AIMemoryMultiHopConfig.hop2DFMaxRatio * Double(totalChunks))
        )

        // Extract candidate terms from hit sentences (fallback: full chunk content).
        var anchorHitCounts: [String: Int] = [:]
        var termParentScore: [String: Double] = [:]
        for anchor in anchors {
            let sourceText = Self.extractHitSentences(from: anchor.content, queryTerms: queryTerms)
            let candidates = Self.extractVocabCandidates(from: sourceText, excluding: queryTerms)
            for term in candidates {
                anchorHitCounts[term, default: 0] += 1
                termParentScore[term] = max(termParentScore[term] ?? 0, anchor.normScore)
            }
        }
        guard !anchorHitCounts.isEmpty else { return [] }

        // Batch query note_chunks_vocab for document frequencies.
        let allTerms = Array(anchorHitCounts.keys)
        var docFreqs: [String: Int] = [:]
        var offset = 0
        while offset < allTerms.count {
            let end = min(offset + AIMemoryMultiHopConfig.vocabBatchSize, allTerms.count)
            let slice = Array(allTerms[offset..<end])
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
            let sql = "SELECT term, doc FROM note_chunks_vocab WHERE term IN (\(placeholders));"
            try? withStatement(sql) { stmt in
                for (i, term) in slice.enumerated() {
                    bindText(stmt, Int32(i + 1), term)
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let term = colString(stmt, 0)
                    let doc = Int(sqlite3_column_int64(stmt, 1))
                    if doc >= dfMin && doc <= dfMax {
                        docFreqs[term] = doc
                    }
                }
            }
            offset = end
        }
        guard !docFreqs.isEmpty else { return [] }

        // Rank surviving terms by anchorHitCount * ln((N - doc + 0.5)/(doc + 0.5) + 1).
        let rankedTerms = docFreqs.compactMap { (term, doc) -> (term: String, score: Double)? in
            guard let hits = anchorHitCounts[term], hits > 0 else { return nil }
            let idf = log((Double(totalChunks) - Double(doc) + 0.5) / (Double(doc) + 0.5) + 1.0)
            return (term, Double(hits) * idf)
        }.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.term < $1.term
        }

        let activatedTerms = rankedTerms.prefix(AIMemoryMultiHopConfig.hop2MaxActivatedTerms).map(\.term)
        guard !activatedTerms.isEmpty else { return [] }

        let orQuery = activatedTerms
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
            .joined(separator: " OR ")

        let sqlLimit = AIMemoryMultiHopConfig.hop2TopKChunks + visitedChunkIDs.count + 10
        let allConds = ["note_chunks_fts MATCH ?"] + filterConditions
        let allStrings = [orQuery] + filterStrings
        let sql = """
        SELECT c.chunk_id, c.path, c.heading_path, c.start_line, c.end_line, c.ordinal, c.content,
               bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0),
               n.path, n.title, n.layer, n.note_type, n.tags_json, n.aliases_json, n.confidence,
               n.reviewed, n.created, n.updated, n.sources_json, n.line_count, n.mtime_ms, n.size_bytes, n.body
        FROM note_chunks_fts
        JOIN note_chunks c ON c.chunk_id = note_chunks_fts.chunk_id
        JOIN notes n ON n.path = c.path
        WHERE \(allConds.joined(separator: " AND "))
        ORDER BY bm25(note_chunks_fts, 0.0, 0.0, 10.0, 6.0, 4.0, 1.0) ASC, n.mtime_ms DESC, c.ordinal ASC
        LIMIT \(sqlLimit);
        """

        var added = 0
        try? withStatement(sql) { stmt in
            var bindIdx: Int32 = 1
            for s in allStrings { bindText(stmt, bindIdx, s); bindIdx += 1 }
            for v in filterInts { sqlite3_bind_int64(stmt, bindIdx, v); bindIdx += 1 }
            while sqlite3_step(stmt) == SQLITE_ROW && added < AIMemoryMultiHopConfig.hop2TopKChunks {
                let chunkID = colString(stmt, 0)
                guard !visitedChunkIDs.contains(chunkID) else { continue }
                let path = colString(stmt, 1)
                let headingPath = colString(stmt, 2)
                let startLine = Int(sqlite3_column_int(stmt, 3))
                let endLine = Int(sqlite3_column_int(stmt, 4))
                let ordinal = Int(sqlite3_column_int(stmt, 5))
                let content = colString(stmt, 6)
                let lexScore = -sqlite3_column_double(stmt, 7)
                let note = decodeNoteRow(stmt, query: query, includeBody: false, linkCounts: linkCounts, columnOffset: 8)

                let combinedText = [note.title, headingPath, note.aliases.joined(separator: " "), note.tags.joined(separator: " "), content].joined(separator: " ")
                let chunkTokens = Self.extractVocabTokenSet(from: combinedText)
                var via = activatedTerms.filter { chunkTokens.contains($0) }
                if via.isEmpty {
                    // Fallback match on substring if FTS token came from a code subword.
                    let lowerAll = combinedText.lowercased()
                    via = activatedTerms.filter { lowerAll.contains($0) }
                }
                if via.isEmpty {
                    via = Array(activatedTerms.prefix(1))
                }
                let parentScore = via.compactMap { termParentScore[$0] }.max() ?? 0

                let candidate = MultiHopChunkCandidate(
                    chunkID: chunkID,
                    path: path,
                    headingPath: headingPath,
                    startLine: startLine,
                    endLine: endLine,
                    ordinal: ordinal,
                    content: content,
                    lexicalScore: max(0.0001, lexScore),
                    normScore: 0,
                    parentScore: parentScore,
                    hop: 2,
                    viaTerms: via,
                    note: note
                )
                Self.mergeHop2Candidate(candidate, into: &hop2ByChunkID)
                added += 1
            }
        }

        return activatedTerms
    }

    private static func mergeHop2Candidate(
        _ incoming: MultiHopChunkCandidate,
        into map: inout [String: MultiHopChunkCandidate]
    ) {
        guard var existing = map[incoming.chunkID] else {
            map[incoming.chunkID] = incoming
            return
        }
        existing.lexicalScore = max(existing.lexicalScore, incoming.lexicalScore)
        existing.parentScore = max(existing.parentScore, incoming.parentScore)
        var seen = Set(existing.viaTerms)
        for t in incoming.viaTerms where seen.insert(t).inserted {
            existing.viaTerms.append(t)
        }
        map[incoming.chunkID] = existing
    }

    // MARK: - Query & unicode61 Candidate Extraction

    private static let vocabStopwords: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "are", "was", "were",
        "not", "but", "can", "has", "have", "had", "you", "your", "its", "into",
        "onto", "via", "use", "used", "using", "all", "any", "one", "two", "also",
        "will", "would", "could", "should", "may", "might", "only", "when", "then",
        "than", "more", "most", "some", "such", "each", "both", "same", "other",
        "http", "https", "www", "com", "org", "net", "md", "json", "yaml", "txt",
        "true", "false", "null", "none", "nil",
        // High-frequency generic CJK bigrams (Unicode-escaped to satisfy check-l10n.py)
        "\u{6240}\u{6709}", "\u{4F7F}\u{7528}", "\u{901A}\u{8FC7}", "\u{8FDB}\u{884C}", "\u{53EF}\u{4EE5}",
        "\u{4EE5}\u{53CA}", "\u{56E0}\u{4E3A}", "\u{6240}\u{4EE5}", "\u{907F}\u{514D}", "\u{5B8C}\u{6210}",
        "\u{76F4}\u{63A5}", "\u{9ED8}\u{8BA4}", "\u{4E0D}\u{4F1A}", "\u{4E0D}\u{80FD}", "\u{4E0D}\u{8981}",
        "\u{4E3A}\u{4E86}", "\u{65B9}\u{5F0F}", "\u{6CA1}\u{6709}", "\u{5DF2}\u{7ECF}", "\u{6216}\u{8005}",
        "\u{5176}\u{4E2D}", "\u{8FD9}\u{4E2A}", "\u{90A3}\u{4E2A}", "\u{4E00}\u{4E2A}", "\u{6211}\u{4EEC}",
        "\u{4F60}\u{4EEC}", "\u{4ED6}\u{4EEC}", "\u{76F8}\u{5173}", "\u{5176}\u{4ED6}", "\u{5982}\u{679C}",
        "\u{652F}\u{6301}", "\u{9700}\u{8981}", "\u{5305}\u{62EC}", "\u{7136}\u{540E}", "\u{8FD9}\u{91CC}",
        "\u{90A3}\u{91CC}", "\u{65F6}\u{5019}", "\u{95EE}\u{9898}", "\u{60C5}\u{51B5}"
    ]

    static func extractSearchQueryTerms(_ rawQuery: String) -> Set<String> {
        var terms: Set<String> = []
        let tokenized = AISessionStore.tokenizeForFTS(rawQuery)
        for tok in tokenized.split(whereSeparator: \.isWhitespace) {
            let lower = tok.lowercased()
            if !lower.isEmpty {
                terms.insert(lower)
            }
        }
        // Also add unicode61-split pieces (e.g. `busy_timeout` -> `busy`, `timeout`).
        for tok in extractVocabTokenSet(from: rawQuery) {
            terms.insert(tok)
        }
        return terms
    }

    private static func extractHitSentences(from content: String, queryTerms: Set<String>) -> String {
        guard !queryTerms.isEmpty else { return content }
        let delimiters = CharacterSet(charactersIn: "。\n！？!?；;")
        let sentences = content.components(separatedBy: delimiters)
        var hit: [String] = []
        for s in sentences {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if queryTerms.contains(where: { lower.contains($0) }) {
                hit.append(trimmed)
            }
        }
        return hit.isEmpty ? content : hit.joined(separator: "\n")
    }

    /// Extracts lowercase tokens matching SQLite FTS5 `unicode61` tokenization rules:
    /// `_` and punctuation act as separators, so alphanumeric runs are emitted individually
    /// (e.g., `modernc.org/sqlite` -> `modernc`, `org`, `sqlite`; `mbp-m4pro` -> `mbp`, `m4pro`).
    static func extractVocabTokenSet(from text: String) -> Set<String> {
        var tokens: Set<String> = []
        var cjkBuffer: [Character] = []
        var alnumBuffer: [Character] = []

        func flushCJK() {
            guard !cjkBuffer.isEmpty else { return }
            if cjkBuffer.count == 1 {
                tokens.insert(String(cjkBuffer))
            } else {
                for i in 0..<(cjkBuffer.count - 1) {
                    tokens.insert(String(cjkBuffer[i]) + String(cjkBuffer[i + 1]))
                }
            }
            cjkBuffer.removeAll(keepingCapacity: true)
        }

        func flushAlnum() {
            guard !alnumBuffer.isEmpty else { return }
            tokens.insert(String(alnumBuffer).lowercased())
            alnumBuffer.removeAll(keepingCapacity: true)
        }

        for ch in text {
            if isCJKCharacterForVocab(ch) {
                flushAlnum()
                cjkBuffer.append(ch)
            } else if ch.isLetter || ch.isNumber {
                flushCJK()
                alnumBuffer.append(ch)
            } else {
                flushCJK()
                flushAlnum()
            }
        }
        flushCJK()
        flushAlnum()
        return tokens
    }

    static func extractVocabCandidates(from text: String, excluding excluded: Set<String>) -> Set<String> {
        let raw = extractVocabTokenSet(from: text)
        var out: Set<String> = []
        for token in raw {
            guard !excluded.contains(token) else { continue }
            guard !vocabStopwords.contains(token) else { continue }
            if token.unicodeScalars.allSatisfy(\.isASCII) {
                guard token.count >= 2 else { continue }
                let allDigits = token.unicodeScalars.allSatisfy { $0.value >= 0x30 && $0.value <= 0x39 }
                guard !allDigits else { continue }
                out.insert(token)
            } else {
                // CJK bigram (2 chars)
                guard token.count >= 2 else { continue }
                out.insert(token)
            }
        }
        return out
    }

    private static func isCJKCharacterForVocab(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF,
                 0x3400...0x4DBF,
                 0x3040...0x309F,
                 0x30A0...0x30FF,
                 0xAC00...0xD7AF:
                return true
            default:
                continue
            }
        }
        return false
    }
}
