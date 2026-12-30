// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"strings"
	"testing"
)

func TestParseMarkdownBlocks(t *testing.T) {
	input := strings.Join([]string{
		"# 标题一",
		"",
		"这是一段包含 **加粗** 和 `code` 的文字。",
		"",
		"- 第一项",
		"- 第二项",
		"",
		"> 引用说明",
		"",
		"```go",
		"fmt.Println(\"ok\")",
		"```",
		"",
		"---",
		"",
		"1. 步骤一",
	}, "\n")

	blocks := parseMarkdownBlocks(input)
	if len(blocks) != 8 {
		t.Fatalf("expected 8 blocks, got %d: %+v", len(blocks), blocks)
	}
	if blocks[0].kind != mdHeading || blocks[0].level != 1 || blocks[0].text != "标题一" {
		t.Fatalf("unexpected heading block: %+v", blocks[0])
	}
	if blocks[1].kind != mdParagraph || cleanInlineMarkdown(blocks[1].text) != "这是一段包含 加粗 和 code 的文字。" {
		t.Fatalf("unexpected paragraph block: %+v", blocks[1])
	}
	if blocks[2].kind != mdListItem || blocks[2].marker != "•" {
		t.Fatalf("unexpected bullet block: %+v", blocks[2])
	}
	if blocks[4].kind != mdBlockquote || blocks[4].text != "引用说明" {
		t.Fatalf("unexpected quote block: %+v", blocks[4])
	}
	if blocks[5].kind != mdCodeBlock || blocks[5].lang != "go" || blocks[5].text != `fmt.Println("ok")` {
		t.Fatalf("unexpected code block: %+v", blocks[5])
	}
	if blocks[6].kind != mdDivider {
		t.Fatalf("expected divider block, got %+v", blocks[6])
	}
	if blocks[7].kind != mdListItem || blocks[7].marker != "1." {
		t.Fatalf("unexpected numbered list block: %+v", blocks[7])
	}
	if !strings.Contains(blocks[1].cleanText, "`code`") {
		t.Fatalf("expected inline backticks preserved in cleanText, got %q", blocks[1].cleanText)
	}
}

func TestParseMarkdownTable(t *testing.T) {
	input := strings.Join([]string{
		"| 指标 | Before | After |",
		"| --- | :---: | ---: |",
		"| 扫描耗时 | 9.6s | `2.3s` |",
		"| 内存 | 500MB | 25MB |",
	}, "\n")
	blocks := parseMarkdownBlocks(input)
	if len(blocks) != 1 || blocks[0].kind != mdTable {
		t.Fatalf("expected 1 table block, got %+v", blocks)
	}
	if len(blocks[0].headers) != 3 || blocks[0].headers[0] != "指标" {
		t.Fatalf("unexpected headers: %+v", blocks[0].headers)
	}
	if len(blocks[0].rows) != 2 || blocks[0].rows[0][2] != "`2.3s`" {
		t.Fatalf("unexpected rows: %+v", blocks[0].rows)
	}
}

func TestMarkdownCacheMultiSessionLRU(t *testing.T) {
	c := newMarkdownCache()
	c.maxEntries = 3

	rawA := "# Session A\n\nHello world from session A."
	rawB := "# Session B\n\nHello world from session B."
	rawC := "# Session C\n\nHello world from session C."
	rawD := "# Session D\n\nHello world from session D."

	// Populate A, B
	_ = c.getOrParse("sess-a", 1, "assistant", rawA)
	_ = c.getOrParse("sess-b", 1, "assistant", rawB)
	if c.misses != 2 || c.hits != 0 {
		t.Fatalf("expected 2 misses / 0 hits, got misses=%d hits=%d", c.misses, c.hits)
	}

	// Switching A -> B -> A must hit cache without reparsing.
	_ = c.getOrParse("sess-a", 1, "assistant", rawA)
	if c.misses != 2 || c.hits != 1 {
		t.Fatalf("expected cache hit on returning to sess-a, got misses=%d hits=%d", c.misses, c.hits)
	}

	// Insert C (len=3), then D evicts LRU (sess-b, since sess-a was just promoted).
	_ = c.getOrParse("sess-c", 1, "assistant", rawC)
	_ = c.getOrParse("sess-d", 1, "assistant", rawD)
	if c.lru.Len() != 3 || len(c.entries) != 3 {
		t.Fatalf("expected bounded cache size 3, got lru=%d map=%d", c.lru.Len(), len(c.entries))
	}

	// sess-a should still be a hit; sess-b should have been evicted (miss).
	_ = c.getOrParse("sess-a", 1, "assistant", rawA)
	if c.hits != 2 || c.misses != 4 {
		t.Fatalf("expected sess-a hit after eviction of sess-b, got misses=%d hits=%d", c.misses, c.hits)
	}
	_ = c.getOrParse("sess-b", 1, "assistant", rawB)
	if c.misses != 5 {
		t.Fatalf("expected sess-b evicted (miss), got misses=%d", c.misses)
	}

	// Changed content at same length must invalidate cache.
	rawBMod := "# Session X\n\nHello world from session B."
	if len(rawBMod) != len(rawB) {
		t.Fatalf("test setup error: expected same length")
	}
	blocks := c.getOrParse("sess-b", 1, "assistant", rawBMod)
	if c.misses != 6 {
		t.Fatalf("expected miss on modified content, got misses=%d", c.misses)
	}
	if blocks[0].text != "Session X" {
		t.Fatalf("expected updated heading, got %+v", blocks[0])
	}
}

func TestMarkdownCacheFingerprintZeroAlloc(t *testing.T) {
	large := strings.Repeat("func example(x int) int { return x + 1 }\n", 200)
	// Confirm cache hits allocate zero bytes per lookup and remain O(1).
	c := newMarkdownCache()
	_ = c.getOrParse("sess-z", 1, "assistant", large)
	allocs := testing.AllocsPerRun(100, func() {
		_ = c.getOrParse("sess-z", 1, "assistant", large)
	})
	if allocs != 0 {
		t.Fatalf("expected 0 allocs on cache hit, got %v", allocs)
	}
	// Verify edits in head, mid, and tail all change fingerprint for >128B input.
	base := fastContentFingerprint(large)
	mutateAt := func(pos int, b byte) string {
		buf := []byte(large)
		buf[pos] = b
		return string(buf)
	}
	for _, pos := range []int{0, len(large) / 4, len(large) / 2, 3 * len(large) / 4, len(large) - 1} {
		if fastContentFingerprint(mutateAt(pos, 'Z')) == base {
			t.Fatalf("fingerprint did not change for mutation at index %d", pos)
		}
	}
}

func TestMarkdownLongCodeBlockChunking(t *testing.T) {
	lines := make([]string, 105)
	for i := range lines {
		lines[i] = fmt.Sprintf("line %03d: value := %d", i+1, i*2)
	}
	raw := "```diff\n" + strings.Join(lines, "\n") + "\n```"
	blocks := parseMarkdownBlocks(raw)
	if len(blocks) != 1 || blocks[0].kind != mdCodeBlock {
		t.Fatalf("expected 1 code block, got %+v", blocks)
	}
	chunks := blocks[0].codeChunks()
	// 105 lines with chunk size 40 -> 3 chunks (40, 40, 25).
	if len(chunks) != 3 {
		t.Fatalf("expected 3 chunks for 105 lines, got %d", len(chunks))
	}
	for i, ch := range chunks {
		n := len(strings.Split(ch, "\n"))
		if n > mdCodeChunkLines {
			t.Fatalf("chunk %d exceeded %d lines: got %d", i, mdCodeChunkLines, n)
		}
	}
	rejoined := strings.Join(chunks, "\n")
	if rejoined != blocks[0].text {
		t.Fatalf("rejoined chunks do not match original code block text")
	}
	expected := strings.Join(lines, "\n")
	if rejoined != expected {
		t.Fatalf("rejoined chunks do not preserve exact line content")
	}

	// Short code block (<= 40 lines) stays a single chunk.
	shortLines := lines[:40]
	shortBlocks := parseMarkdownBlocks("```go\n" + strings.Join(shortLines, "\n") + "\n```")
	if got := len(shortBlocks[0].codeChunks()); got != 1 {
		t.Fatalf("expected 1 chunk for 40-line code block, got %d", got)
	}
}

func TestComputeMarkdownTableColumnWeights(t *testing.T) {
	headers := []string{"目录", "数量", "说明"}
	rows := [][]string{
		{"00_precheck/", "3 份", "发版前只读预检（支付方式 code 化、双开关、历史刷新）"},
		{"optional/", "11 份", "按环境现状条件执行（与 permission-config-tapd-1001366 重叠的 7 份目录、统计页对齐、旧营销表补丁、RECEIPT_CODE_DEFAULT 修复、停用 6 个旧查询按钮）"},
	}
	w := computeMarkdownTableColumnWeights(headers, rows)
	if len(w) != 3 {
		t.Fatalf("expected 3 weights, got %v", w)
	}
	if !(w[2] > w[0] && w[0] > w[1]) {
		t.Fatalf("expected w[2] > w[0] > w[1], got %v", w)
	}
	for i, val := range w {
		if val < 6 || val > 36 {
			t.Fatalf("weight[%d]=%v out of [6, 36]", i, val)
		}
	}
}
