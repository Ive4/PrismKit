// SPDX-License-Identifier: MIT
package hub

import (
	"fmt"
	"strings"

	"github.com/lingcore/prismkit/clients/prism-node/internal/adapters"
	"github.com/lingcore/prismkit/clients/prism-node/internal/gateway"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

// ToolDisplayName returns the human-friendly display name for a canonical tool ID.
func ToolDisplayName(tool string) string {
	switch strings.ToLower(strings.TrimSpace(tool)) {
	case protocol.ToolAntigravity:
		return "Antigravity"
	case protocol.ToolClaude:
		return "Claude Code"
	case protocol.ToolCodex:
		return "Codex"
	case protocol.ToolT3Code:
		return "T3 Code"
	case protocol.ToolAlma:
		return "Alma / Herdr"
	case protocol.ToolGemini:
		return "Gemini CLI"
	case protocol.ToolOpenCode:
		return "OpenCode"
	case protocol.ToolCursor:
		return "Cursor"
	case protocol.ToolWindsurf:
		return "Windsurf"
	case protocol.ToolPi:
		return "Pi"
	case protocol.ToolAmp:
		return "Amp"
	case protocol.ToolHermes:
		return "Hermes"
	case protocol.ToolAider:
		return "Aider"
	case protocol.ToolCustom:
		return "Custom"
	default:
		return tool
	}
}

// SanitizeSession sanitizes turn text and metadata on a CanonicalSession copy.
func SanitizeSession(sess protocol.CanonicalSession, redactSecrets bool) protocol.CanonicalSession {
	cp := sess
	cp.Title = adapters.SanitizeText(cp.Title, redactSecrets)
	cp.Models = append([]string(nil), sess.Models...)
	cp.TouchedFiles = append([]string(nil), sess.TouchedFiles...)
	if len(sess.Turns) > 0 {
		turns := make([]protocol.CanonicalTurn, len(sess.Turns))
		for i, t := range sess.Turns {
			tCopy := t
			tCopy.UserText = adapters.SanitizeText(t.UserText, redactSecrets)
			tCopy.AssistantText = adapters.SanitizeText(t.AssistantText, redactSecrets)
			if len(t.ToolSummary) > 0 {
				ts := make([]string, len(t.ToolSummary))
				for j, item := range t.ToolSummary {
					ts[j] = adapters.SanitizeText(item, redactSecrets)
				}
				tCopy.ToolSummary = ts
			} else {
				tCopy.ToolSummary = []string{}
			}
			turns[i] = tCopy
		}
		cp.Turns = turns
	}
	cp.NormalizeSlices()
	return cp
}

// BuildOutlineResponse constructs an L2 OutlineResponse from a hydrated CanonicalSession.
func BuildOutlineResponse(detail *protocol.CanonicalSession) *gateway.OutlineResponse {
	if detail == nil {
		return nil
	}
	turns := make([]gateway.OutlineTurn, 0, len(detail.Turns))
	for _, t := range detail.Turns {
		turns = append(turns, gateway.OutlineTurn{
			TurnIndex:        t.TurnIndex,
			TimestampMs:      t.TimestampMs,
			UserPreview:      store.PreviewText(t.UserText, 120),
			AssistantPreview: store.PreviewText(t.AssistantText, 160),
			ToolCount:        len(t.ToolSummary),
			ApproxChars:      len([]rune(t.UserText)) + len([]rune(t.AssistantText)),
		})
	}
	turnCount := detail.TurnCount
	if len(detail.Turns) > turnCount {
		turnCount = len(detail.Turns)
	}
	models := detail.Models
	if models == nil {
		models = []string{}
	}
	touched := detail.TouchedFiles
	if touched == nil {
		touched = []string{}
	}
	return &gateway.OutlineResponse{
		OK:              true,
		GlobalID:        detail.GlobalID,
		NodeID:          detail.NodeID,
		NodeName:        detail.NodeName,
		Tool:            detail.Tool,
		ViaOrchestrator: detail.ViaOrchestrator,
		ProjectName:     detail.ProjectName,
		ProjectPath:     detail.ProjectPath,
		GitBranch:       detail.GitBranch,
		Title:           detail.Title,
		Models:          models,
		TouchedFiles:    touched,
		StartedAtMs:     detail.StartedAtMs,
		UpdatedAtMs:     detail.UpdatedAtMs,
		TurnCount:       turnCount,
		Outline:         turns,
	}
}

// BuildExcerptResponse constructs an L3 ExcerptResponse matching Mac AISessionStore.buildExcerpt.
func BuildExcerptResponse(detail *protocol.CanonicalSession, fromTurn, toTurn, maxChars int) *gateway.ExcerptResponse {
	if detail == nil {
		return nil
	}
	safeFrom := fromTurn
	if safeFrom < 1 {
		safeFrom = 1
	}
	safeTo := toTurn
	if safeTo < safeFrom {
		safeTo = safeFrom
	}
	safeMax := maxChars
	if safeMax < 200 {
		safeMax = 200
	}
	if safeMax > 100_000 {
		safeMax = 100_000
	}

	var filtered []protocol.CanonicalTurn
	for _, t := range detail.Turns {
		if t.TurnIndex >= safeFrom && t.TurnIndex <= safeTo {
			filtered = append(filtered, t)
		}
	}

	acc := 0
	truncated := false
	chosen := make([]protocol.CanonicalTurn, 0, len(filtered))

	for _, turn := range filtered {
		tCopy := turn
		tCopy.ToolSummary = append([]string{}, turn.ToolSummary...)
		toolsJoined := strings.Join(tCopy.ToolSummary, " ")
		cost := len([]rune(tCopy.UserText)) + len([]rune(tCopy.AssistantText)) + len([]rune(toolsJoined))
		if acc+cost <= safeMax {
			chosen = append(chosen, tCopy)
			acc += cost
			continue
		}
		remaining := safeMax - acc
		if remaining > 60 {
			maxToolsBudget := remaining / 4
			if toolsLen := len([]rune(toolsJoined)); toolsLen < maxToolsBudget {
				maxToolsBudget = toolsLen
			}
			var trimmedTools []string
			usedTools := 0
			for _, tool := range tCopy.ToolSummary {
				l := len([]rune(tool))
				if usedTools+l+1 <= maxToolsBudget {
					trimmedTools = append(trimmedTools, tool)
					usedTools += l + 1
				} else {
					break
				}
			}
			if trimmedTools == nil {
				trimmedTools = []string{}
			}
			tCopy.ToolSummary = trimmedTools

			textRemaining := remaining - usedTools
			if textRemaining < 40 {
				textRemaining = 40
			}
			half := textRemaining / 2
			uRunes := []rune(tCopy.UserText)
			if len(uRunes) > half {
				tCopy.UserText = string(uRunes[:half]) + "..."
			}
			asstBudget := textRemaining - len([]rune(tCopy.UserText))
			if asstBudget < 20 {
				asstBudget = 20
			}
			aRunes := []rune(tCopy.AssistantText)
			if len(aRunes) > asstBudget {
				tCopy.AssistantText = string(aRunes[:asstBudget]) + "..."
			}
			chosen = append(chosen, tCopy)
		}
		truncated = true
		break
	}

	return &gateway.ExcerptResponse{
		OK:        true,
		GlobalID:  detail.GlobalID,
		Title:     detail.Title,
		Tool:      detail.Tool,
		NodeName:  detail.NodeName,
		FromTurn:  safeFrom,
		ToTurn:    safeTo,
		MaxChars:  safeMax,
		Truncated: truncated,
		Turns:     chosen,
	}
}

// FormatMarkdown formats a full CanonicalSession as Markdown (matching Mac AISessionStore.formatMarkdown).
func FormatMarkdown(session *protocol.CanonicalSession) string {
	return FormatMarkdownWithOptions(session, true, true)
}

// FormatMarkdownWithOptions formats a CanonicalSession as Markdown with optional metadata header and tool summaries.
func FormatMarkdownWithOptions(session *protocol.CanonicalSession, includeMetadataHeader, includeToolSummary bool) string {
	if session == nil {
		return ""
	}
	title := strings.TrimSpace(session.Title)
	if title == "" {
		title = session.RawSessionID
	}
	var lines []string
	lines = append(lines, "# "+title, "")
	if includeMetadataHeader {
		lines = append(lines, fmt.Sprintf("- **Global ID**: `%s`", session.GlobalID))
		lines = append(lines, fmt.Sprintf("- **Node**: %s (`%s`, %s)", session.NodeName, session.NodeID, session.Platform))
		if strings.TrimSpace(session.ViaOrchestrator) != "" {
			lines = append(lines, fmt.Sprintf("- **Tool**: %s via %s", ToolDisplayName(session.Tool), ToolDisplayName(session.ViaOrchestrator)))
		} else {
			lines = append(lines, fmt.Sprintf("- **Tool**: %s", ToolDisplayName(session.Tool)))
		}
		if session.ProjectPath != "" {
			lines = append(lines, fmt.Sprintf("- **Project**: `%s`", session.ProjectPath))
		}
		if session.GitBranch != "" {
			lines = append(lines, fmt.Sprintf("- **Branch**: `%s`", session.GitBranch))
		}
		if len(session.Models) > 0 {
			lines = append(lines, "- **Models**: "+strings.Join(session.Models, ", "))
		}
		if len(session.TouchedFiles) > 0 {
			limit := len(session.TouchedFiles)
			if limit > 30 {
				limit = 30
			}
			formatted := make([]string, limit)
			for i := 0; i < limit; i++ {
				formatted[i] = "`" + session.TouchedFiles[i] + "`"
			}
			lines = append(lines, "- **Touched Files**: "+strings.Join(formatted, ", "))
		}
		lines = append(lines, "")
	}

	for _, turn := range session.Turns {
		lines = append(lines, fmt.Sprintf("## Turn %d", turn.TurnIndex))
		if turn.UserText != "" {
			lines = append(lines, "### User", turn.UserText, "")
		}
		if turn.AssistantText != "" {
			lines = append(lines, "### Assistant", turn.AssistantText, "")
		}
		if includeToolSummary && len(turn.ToolSummary) > 0 {
			lines = append(lines, "### Tools")
			for _, summary := range turn.ToolSummary {
				lines = append(lines, fmt.Sprintf("- `%s`", summary))
			}
			lines = append(lines, "")
		}
	}
	return strings.Join(lines, "\n")
}

// FormatHandoffMarkdown produces a concise continuation brief matching Mac AISessionStore.formatHandoffMarkdown.
func FormatHandoffMarkdown(session *protocol.CanonicalSession, lastTurns int) string {
	if session == nil {
		return ""
	}
	tail := session.Turns
	showingLabel := "showing all"
	if lastTurns > 0 {
		showingLabel = "showing last"
		if len(tail) > lastTurns {
			tail = tail[len(tail)-lastTurns:]
		}
	}
	title := strings.TrimSpace(session.Title)
	if title == "" {
		title = session.RawSessionID
	}
	totalTurns := session.TurnCount
	if len(session.Turns) > totalTurns {
		totalTurns = len(session.Turns)
	}

	var lines []string
	lines = append(lines, "# Session Handoff: "+title, "")
	lines = append(lines, fmt.Sprintf("- **Source**: `%s` (%s @ %s)", session.GlobalID, ToolDisplayName(session.Tool), session.NodeName))
	if session.ProjectPath != "" {
		lines = append(lines, fmt.Sprintf("- **Project**: `%s`", session.ProjectPath))
	}
	if session.GitBranch != "" {
		lines = append(lines, fmt.Sprintf("- **Branch**: `%s`", session.GitBranch))
	}
	lines = append(lines, fmt.Sprintf("- **Total Turns**: %d (%s %d)", totalTurns, showingLabel, len(tail)))

	if len(session.TouchedFiles) > 0 {
		lines = append(lines, "", "## Touched Files")
		limit := len(session.TouchedFiles)
		if limit > 20 {
			limit = 20
		}
		for i := 0; i < limit; i++ {
			lines = append(lines, fmt.Sprintf("- `%s`", session.TouchedFiles[i]))
		}
	}

	lines = append(lines, "", "## Recent Context")
	for _, turn := range tail {
		lines = append(lines, fmt.Sprintf("### Turn %d", turn.TurnIndex))
		if turn.UserText != "" {
			lines = append(lines, "**User:** "+store.PreviewText(turn.UserText, 600))
		}
		if turn.AssistantText != "" {
			lines = append(lines, "**Assistant:** "+store.PreviewText(turn.AssistantText, 800))
		}
		if len(turn.ToolSummary) > 0 {
			limit := len(turn.ToolSummary)
			if limit > 8 {
				limit = 8
			}
			lines = append(lines, "**Tools:** "+strings.Join(turn.ToolSummary[:limit], "; "))
		}
		lines = append(lines, "")
	}
	return strings.Join(lines, "\n")
}
