// SPDX-License-Identifier: MIT
package store

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

func isCJKRune(r rune) bool {
	switch {
	case r >= 0x4E00 && r <= 0x9FFF: // CJK Unified Ideographs
		return true
	case r >= 0x3400 && r <= 0x4DBF: // CJK Extension A
		return true
	case r >= 0x3040 && r <= 0x309F: // Hiragana
		return true
	case r >= 0x30A0 && r <= 0x30FF: // Katakana
		return true
	case r >= 0xAC00 && r <= 0xD7AF: // Hangul
		return true
	default:
		return false
	}
}

// TokenizeForFTS splits CJK runs into overlapping bigrams (and single runes for 1-char runs)
// while keeping ASCII/Latin word runs intact for SQLite FTS5 unicode61.
func TokenizeForFTS(text string) string {
	if text == "" {
		return ""
	}
	var tokens []string
	var cjkBuf []rune
	var wordBuf []rune

	flushCJK := func() {
		if len(cjkBuf) == 0 {
			return
		}
		if len(cjkBuf) == 1 {
			tokens = append(tokens, string(cjkBuf))
		} else {
			for i := 0; i < len(cjkBuf)-1; i++ {
				tokens = append(tokens, string(cjkBuf[i:i+2]))
			}
		}
		cjkBuf = cjkBuf[:0]
	}

	flushWord := func() {
		if len(wordBuf) == 0 {
			return
		}
		tokens = append(tokens, string(wordBuf))
		wordBuf = wordBuf[:0]
	}

	for _, r := range text {
		if isCJKRune(r) {
			flushWord()
			cjkBuf = append(cjkBuf, r)
		} else if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_' {
			flushCJK()
			wordBuf = append(wordBuf, r)
		} else {
			flushCJK()
			flushWord()
		}
	}
	flushCJK()
	flushWord()
	return strings.Join(tokens, " ")
}

// TokenizeForMemoryFTS extends TokenizeForFTS for memory/wiki indexing:
// CJK runs emit overlapping bigrams (or single rune for length 1), while ASCII
// identifier runs emit the original token followed by deduplicated lowercase
// subwords split on underscores and camelCase boundaries (aB, ABc).
// Single-letter non-digit fragments are ignored (e.g. v2 is kept, a is dropped).
func TokenizeForMemoryFTS(text string) string {
	if text == "" {
		return ""
	}
	var tokens []string
	var cjkBuf []rune
	var wordBuf []rune

	flushCJK := func() {
		if len(cjkBuf) == 0 {
			return
		}
		if len(cjkBuf) == 1 {
			tokens = append(tokens, string(cjkBuf))
		} else {
			for i := 0; i < len(cjkBuf)-1; i++ {
				tokens = append(tokens, string(cjkBuf[i:i+2]))
			}
		}
		cjkBuf = cjkBuf[:0]
	}

	flushWord := func() {
		if len(wordBuf) == 0 {
			return
		}
		orig := string(wordBuf)
		tokens = append(tokens, orig)
		if isASCIIIdentifierRunes(wordBuf) {
			seen := map[string]bool{strings.ToLower(orig): true}
			for _, sub := range splitIdentifierSubwords(orig) {
				low := strings.ToLower(sub)
				if !hasDigitRune(low) && utf8.RuneCountInString(low) < 2 {
					continue
				}
				if seen[low] {
					continue
				}
				seen[low] = true
				tokens = append(tokens, low)
			}
		}
		wordBuf = wordBuf[:0]
	}

	for _, r := range text {
		if isCJKRune(r) {
			flushWord()
			cjkBuf = append(cjkBuf, r)
		} else if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_' {
			flushCJK()
			wordBuf = append(wordBuf, r)
		} else {
			flushCJK()
			flushWord()
		}
	}
	flushCJK()
	flushWord()
	return strings.Join(tokens, " ")
}

func isASCIIIdentifierRunes(runes []rune) bool {
	for _, r := range runes {
		if r > 127 {
			return false
		}
	}
	return true
}

func hasDigitRune(s string) bool {
	for _, r := range s {
		if unicode.IsDigit(r) {
			return true
		}
	}
	return false
}

func splitIdentifierSubwords(ident string) []string {
	var out []string
	for _, part := range strings.Split(ident, "_") {
		if part == "" {
			continue
		}
		runes := []rune(part)
		start := 0
		for i := 1; i < len(runes); i++ {
			prev := runes[i-1]
			curr := runes[i]
			split := false
			// aB boundary
			if unicode.IsLower(prev) && unicode.IsUpper(curr) {
				split = true
			} else if unicode.IsUpper(prev) && unicode.IsUpper(curr) && i+1 < len(runes) && unicode.IsLower(runes[i+1]) {
				// ABc boundary (e.g. AIMemory -> AI + Memory)
				split = true
			}
			if split {
				out = append(out, string(runes[start:i]))
				start = i
			}
		}
		out = append(out, string(runes[start:]))
	}
	return out
}

// ContainsSingleCharCJKToken reports whether any whitespace-separated token in rawQuery
// reduces to a single CJK rune (which cannot match multi-char CJK bigram tokens in FTS5).
func ContainsSingleCharCJKToken(rawQuery string) bool {
	trimmed := strings.TrimSpace(rawQuery)
	if trimmed == "" {
		return false
	}
	for _, part := range strings.Fields(trimmed) {
		tokenized := TokenizeForFTS(part)
		for _, sub := range strings.Fields(tokenized) {
			if utf8.RuneCountInString(sub) == 1 {
				r, _ := utf8.DecodeRuneInString(sub)
				if isCJKRune(r) {
					return true
				}
			}
		}
	}
	return false
}

// BuildFTSMatchQuery translates a user query into a safe SQLite FTS5 MATCH expression
// matching the macOS AISessionStore bigram + prefix query semantics.
func BuildFTSMatchQuery(rawQuery string) string {
	trimmed := strings.TrimSpace(rawQuery)
	if trimmed == "" {
		return ""
	}
	var clauses []string
	for _, part := range strings.Fields(trimmed) {
		tokenized := TokenizeForFTS(part)
		for _, sub := range strings.Fields(tokenized) {
			hasSearchable := false
			allCJK := true
			runeCount := 0
			for _, r := range sub {
				runeCount++
				if unicode.IsLetter(r) || unicode.IsDigit(r) || isCJKRune(r) {
					hasSearchable = true
				}
				if !isCJKRune(r) {
					allCJK = false
				}
			}
			if !hasSearchable {
				continue
			}
			escaped := strings.ReplaceAll(sub, `"`, `""`)
			switch {
			case runeCount == 2 && allCJK:
				clauses = append(clauses, `"`+escaped+`"`)
			case runeCount == 1 && allCJK:
				clauses = append(clauses, `"`+escaped+`"`)
			case runeCount >= 2:
				clauses = append(clauses, `"`+escaped+`"*`)
			default:
				clauses = append(clauses, `"`+escaped+`"`)
			}
		}
	}
	return strings.Join(clauses, " AND ")
}

// EscapeLikePattern escapes LIKE wildcards using backslash as the ESCAPE character.
func EscapeLikePattern(raw string) string {
	r := strings.ReplaceAll(raw, `\`, `\\`)
	r = strings.ReplaceAll(r, `%`, `\%`)
	r = strings.ReplaceAll(r, `_`, `\_`)
	return r
}

// PreviewText normalizes whitespace and truncates to at most maxChars runes.
func PreviewText(raw string, maxChars int) string {
	if maxChars <= 0 {
		return ""
	}
	collapsed := strings.Join(strings.Fields(raw), " ")
	if collapsed == "" {
		return ""
	}
	runes := []rune(collapsed)
	if len(runes) <= maxChars {
		return collapsed
	}
	if maxChars <= 3 {
		return string(runes[:maxChars])
	}
	return string(runes[:maxChars-3]) + "..."
}

// ExtractSnippet selects a relevant excerpt from turns around the query match,
// falling back to the first turn or session title.
func ExtractSnippet(turns []protocol.CanonicalTurn, query string, fallbackTitle string) string {
	trimmed := strings.TrimSpace(query)
	if trimmed != "" {
		needles := []string{trimmed}
		for _, tok := range strings.Fields(trimmed) {
			if tok != trimmed {
				needles = append(needles, tok)
			}
		}
		for _, needle := range needles {
			lowerNeedle := strings.ToLower(needle)
			for _, turn := range turns {
				if idx := findCaseInsensitiveRuneIndex(turn.UserText, lowerNeedle); idx >= 0 {
					return snippetAround(turn.UserText, idx, 140)
				}
				if idx := findCaseInsensitiveRuneIndex(turn.AssistantText, lowerNeedle); idx >= 0 {
					return snippetAround(turn.AssistantText, idx, 140)
				}
			}
		}
	}
	if len(turns) > 0 {
		if strings.TrimSpace(turns[0].UserText) != "" {
			return PreviewText(turns[0].UserText, 140)
		}
		if strings.TrimSpace(turns[0].AssistantText) != "" {
			return PreviewText(turns[0].AssistantText, 140)
		}
	}
	return PreviewText(fallbackTitle, 140)
}

func findCaseInsensitiveRuneIndex(haystack, lowerNeedle string) int {
	if haystack == "" || lowerNeedle == "" {
		return -1
	}
	lowerHay := strings.ToLower(haystack)
	byteIdx := strings.Index(lowerHay, lowerNeedle)
	if byteIdx < 0 {
		return -1
	}
	return utf8.RuneCountInString(lowerHay[:byteIdx])
}

func snippetAround(text string, matchRuneIdx int, maxChars int) string {
	runes := []rune(text)
	if matchRuneIdx < 0 || matchRuneIdx >= len(runes) {
		return PreviewText(text, maxChars)
	}
	start := matchRuneIdx - 24
	if start < 0 {
		start = 0
	}
	return PreviewText(string(runes[start:]), maxChars)
}
