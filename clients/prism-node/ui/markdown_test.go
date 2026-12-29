// SPDX-License-Identifier: MIT
package main

import (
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
