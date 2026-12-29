// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
)

// SkillDirStatus describes per-directory installation status for an Agent Skill.
type SkillDirStatus struct {
	Dir       string `json:"dir"`
	Label     string `json:"label"`
	Installed bool   `json:"installed"`
	UpToDate  bool   `json:"up_to_date"`
}

// MemoryToolStatus reports install status for memory/session CLIs and Skills.
type MemoryToolStatus struct {
	SessionCLIInstalled bool             `json:"session_cli_installed"`
	SessionCLIPath      string           `json:"session_cli_path"`
	MemoryCLIInstalled  bool             `json:"memory_cli_installed"`
	MemoryCLIPath       string           `json:"memory_cli_path"`
	SessionSkillDirs    []SkillDirStatus `json:"session_skill_dirs"`
	MemorySkillDirs     []SkillDirStatus `json:"memory_skill_dirs"`
}

// MemorySnapshot caches the non-blocking AI Memory state refreshed off the Gio frame loop.
type MemorySnapshot struct {
	Status           memory.StatusSummary
	Lint             *memory.LintReport
	Context          *memory.ContextResponse
	Inbox            []memory.InboxItem
	Notes            []memory.NoteRecord
	Runs             []memory.RunRecord
	Activity         []memory.ActivityItem
	Distill          memory.DistillSnapshot
	Diff             *memory.DiffReport
	SessionLinks     map[string]memory.SessionMemoryLink
	ToolStatus       MemoryToolStatus
	WikiSkill        memory.WikiSkillStatus
	DiscoveredSkills []memory.WikiSkillSummary
	DetectedVaults   []string
}

// memoryViewCache coordinates async refreshes off the Gio UI goroutine.
type memoryViewCache struct {
	mu           sync.RWMutex
	snap         MemorySnapshot
	refreshing   bool
	initialized  bool
	lastRefresh  time.Time
	lastCtxProj  string
	lastNotePath string
	noteDetail   *memory.NoteRecord
	noteLinks    *memory.LinksResponse
	noteLoading  bool
	distillPoll  bool
}

func (mc *memoryViewCache) snapshot() MemorySnapshot {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.snap
}

func (mc *memoryViewCache) isInitialized() bool {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.initialized
}

func (mc *memoryViewCache) isRefreshing() bool {
	mc.mu.RLock()
	defer mc.mu.RUnlock()
	return mc.refreshing
}

func (mc *memoryViewCache) triggerRefresh(app UIController, invalidate func(), ctxProject string, force bool) {
	mc.mu.Lock()
	if mc.refreshing {
		mc.mu.Unlock()
		return
	}
	if !force && mc.initialized && time.Since(mc.lastRefresh) < 1500*time.Millisecond && mc.lastCtxProj == ctxProject {
		mc.mu.Unlock()
		return
	}
	mc.refreshing = true
	mc.lastCtxProj = ctxProject
	mc.mu.Unlock()

	go func() {
		defer func() {
			mc.mu.Lock()
			mc.refreshing = false
			mc.initialized = true
			mc.lastRefresh = time.Now()
			mc.mu.Unlock()
			if invalidate != nil {
				invalidate()
			}
		}()
		st := app.MemoryStatus()
		var lint *memory.LintReport
		var ctxResp *memory.ContextResponse
		var inbox []memory.InboxItem
		var notes []memory.NoteRecord
		var runs []memory.RunRecord
		var activity []memory.ActivityItem
		var diff *memory.DiffReport
		if st.VaultExists {
			if r, err := app.MemoryLint(); err == nil {
				lint = r
			}
			if r, err := app.MemoryContext(ctxProject, 6000); err == nil {
				ctxResp = r
			}
			if items, err := app.MemoryListInbox(""); err == nil {
				inbox = items
			}
			if res, err := app.MemorySearch(memory.SearchFilter{Limit: 400}); err == nil {
				notes = res.Items
			}
			if r, err := app.MemoryListRuns(20); err == nil {
				runs = r
			}
			activity = app.MemoryRecentActivity(8)
			if st.GitDirtyCount > 0 {
				if d, err := app.MemoryDiff(); err == nil {
					diff = d
				}
			}
		}
		distill := app.MemoryDistillSnapshot()
		links := app.MemorySessionLinks()
		tools := app.MemoryToolStatus()
		wikiSkill := app.MemoryWikiSkillStatus()
		vaults := detectCandidateVaults()

		mc.mu.Lock()
		prevDiscovered := mc.snap.DiscoveredSkills
		mc.snap = MemorySnapshot{
			Status:           st,
			Lint:             lint,
			Context:          ctxResp,
			Inbox:            inbox,
			Notes:            notes,
			Runs:             runs,
			Activity:         activity,
			Distill:          distill,
			Diff:             diff,
			SessionLinks:     links,
			ToolStatus:       tools,
			WikiSkill:        wikiSkill,
			DiscoveredSkills: prevDiscovered,
			DetectedVaults:   vaults,
		}
		needPoll := distill.Running && !mc.distillPoll
		if needPoll {
			mc.distillPoll = true
		}
		mc.mu.Unlock()
		if needPoll {
			go mc.pollDistillLoop(app, invalidate, ctxProject)
		}
	}()
}

func (mc *memoryViewCache) pollDistillLoop(app UIController, invalidate func(), ctxProject string) {
	defer func() {
		mc.mu.Lock()
		mc.distillPoll = false
		mc.mu.Unlock()
	}()
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	for range ticker.C {
		d := app.MemoryDistillSnapshot()
		mc.updateDistill(d)
		if invalidate != nil {
			invalidate()
		}
		if !d.Running {
			mc.triggerRefresh(app, invalidate, ctxProject, true)
			return
		}
	}
}

func (mc *memoryViewCache) loadNote(app UIController, invalidate func(), relPath string, force bool) (*memory.NoteRecord, *memory.LinksResponse, bool) {
	if strings.TrimSpace(relPath) == "" {
		return nil, nil, false
	}
	mc.mu.Lock()
	if !force && mc.lastNotePath == relPath && (mc.noteDetail != nil || mc.noteLoading) {
		n, l, loading := mc.noteDetail, mc.noteLinks, mc.noteLoading
		mc.mu.Unlock()
		return n, l, loading
	}
	mc.lastNotePath = relPath
	mc.noteLoading = true
	mc.noteDetail = nil
	mc.noteLinks = nil
	mc.mu.Unlock()

	go func(target string) {
		n, _ := app.MemoryGetNote(target)
		l, _ := app.MemoryGetLinks(target)
		mc.mu.Lock()
		if mc.lastNotePath == target {
			mc.noteDetail = n
			mc.noteLinks = l
			mc.noteLoading = false
		}
		mc.mu.Unlock()
		if invalidate != nil {
			invalidate()
		}
	}(relPath)

	return nil, nil, true
}

func (mc *memoryViewCache) refreshDiff(app UIController, invalidate func()) {
	go func() {
		d, err := app.MemoryDiff()
		if err == nil {
			mc.mu.Lock()
			mc.snap.Diff = d
			mc.mu.Unlock()
			if invalidate != nil {
				invalidate()
			}
		}
	}()
}

func (mc *memoryViewCache) updateDistill(d memory.DistillSnapshot) {
	mc.mu.Lock()
	mc.snap.Distill = d
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setDiscoveredSkills(list []memory.WikiSkillSummary) {
	mc.mu.Lock()
	mc.snap.DiscoveredSkills = list
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setWikiSkillStatus(st memory.WikiSkillStatus) {
	mc.mu.Lock()
	mc.snap.WikiSkill = st
	mc.mu.Unlock()
}

func (mc *memoryViewCache) setWikiSkillError(msg string) {
	mc.mu.Lock()
	mc.snap.WikiSkill.ErrorMessage = msg
	mc.mu.Unlock()
}

func memoryWeekdayLabel(wd int) string {
	switch wd {
	case 0:
		return "周日"
	case 1:
		return "周一"
	case 2:
		return "周二"
	case 3:
		return "周三"
	case 4:
		return "周四"
	case 5:
		return "周五"
	case 6:
		return "周六"
	default:
		return "周日"
	}
}

func memoryScheduleSummary(cfg config.MemoryConfig) string {
	return fmt.Sprintf(
		"每日 %02d:%02d · 每%s %02d:%02d（主力机）",
		cfg.DailyDistillHour,
		cfg.DailyDistillMinute,
		memoryWeekdayLabel(cfg.WeeklyDistillWeekday),
		cfg.WeeklyDistillHour,
		cfg.WeeklyDistillMinute,
	)
}

func memoryScheduleSettingsSubtitle(cfg config.MemoryConfig) string {
	return fmt.Sprintf(
		"主力机每天 %02d:%02d 运行今日整理，每%s %02d:%02d 运行每周升维",
		cfg.DailyDistillHour,
		cfg.DailyDistillMinute,
		memoryWeekdayLabel(cfg.WeeklyDistillWeekday),
		cfg.WeeklyDistillHour,
		cfg.WeeklyDistillMinute,
	)
}

func parseClockHHMM(raw string) (hour, minute int, ok bool) {
	s := strings.TrimSpace(strings.ReplaceAll(raw, "：", ":"))
	parts := strings.Split(s, ":")
	if len(parts) != 2 {
		return 0, 0, false
	}
	var h, m int
	if _, err := fmt.Sscanf(strings.TrimSpace(parts[0]), "%d", &h); err != nil || h < 0 || h > 23 {
		return 0, 0, false
	}
	if _, err := fmt.Sscanf(strings.TrimSpace(parts[1]), "%d", &m); err != nil || m < 0 || m > 59 {
		return 0, 0, false
	}
	return h, m, true
}

func stepClockMinutes(hour, minute, delta int) (int, int) {
	total := (hour*60 + minute + delta) % 1440
	if total < 0 {
		total += 1440
	}
	return total / 60, total % 60
}

// MARK: - Formatting helpers

func shortcutModLabel(key string) string {
	if runtime.GOOS == "darwin" {
		return "⌘" + key
	}
	return "Ctrl+" + key
}

func memoryKindLabel(kind string) string {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case memory.ProposalFact:
		return "事实/偏好"
	case memory.ProposalDecision:
		return "架构决策"
	case memory.ProposalTroubleshooting:
		return "踩坑排障"
	case memory.ProposalIdea:
		return "灵感"
	case memory.ProposalConcept:
		return "概念原理"
	case memory.ProposalEntity:
		return "工具/实体"
	default:
		if kind == "" {
			return "事实/偏好"
		}
		return kind
	}
}

var memoryKindsOrder = []string{
	memory.ProposalFact,
	memory.ProposalDecision,
	memory.ProposalTroubleshooting,
	memory.ProposalIdea,
	memory.ProposalConcept,
	memory.ProposalEntity,
}

func memoryLayerLabel(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return "Wiki"
	case memory.LayerMemory:
		return "Memory"
	case memory.LayerLearning:
		return "Learning"
	case memory.LayerRaw:
		return "Raw"
	case memory.LayerTemplates:
		return "Templates"
	default:
		return "Root"
	}
}

func memoryLayerDir(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return "10-Wiki"
	case memory.LayerMemory:
		return "20-Memory"
	case memory.LayerLearning:
		return "Learning"
	case memory.LayerRaw:
		return "00-Raw"
	case memory.LayerTemplates:
		return "90-Templates"
	default:
		return ""
	}
}

func memoryLayerGuard(layer string) string {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerLearning:
		return "受保护"
	case memory.LayerRaw:
		return "只读"
	default:
		return ""
	}
}

func memoryLayerIcon(layer string) vecIcon {
	switch strings.ToLower(strings.TrimSpace(layer)) {
	case memory.LayerWiki:
		return iconBook
	case memory.LayerMemory:
		return iconUser
	case memory.LayerLearning:
		return iconCalendar
	case memory.LayerRaw:
		return iconArchive
	case memory.LayerTemplates:
		return iconDoc
	default:
		return iconNote
	}
}

func memoryRunnerLabel(preset string) string {
	switch strings.ToLower(strings.TrimSpace(preset)) {
	case config.MemoryRunnerClaude:
		return "Claude Code"
	case config.MemoryRunnerCodex:
		return "Codex"
	case config.MemoryRunnerAGY:
		return "Antigravity (agy)"
	case config.MemoryRunnerCustom:
		return "自定义命令"
	default:
		return "Claude Code"
	}
}

func memoryRunnerCommandPreview(cfg config.MemoryConfig) string {
	vault := abbreviateHomePath(cfg.VaultPath)
	if vault == "" {
		vault = "<vault>"
	}
	switch strings.ToLower(strings.TrimSpace(cfg.AgentRunnerPreset)) {
	case config.MemoryRunnerCodex:
		return fmt.Sprintf("codex exec -C %s -", vault)
	case config.MemoryRunnerAGY:
		return fmt.Sprintf("agy --mode accept-edits --add-dir %s -p \"<prompt>\"", vault)
	case config.MemoryRunnerCustom:
		if strings.TrimSpace(cfg.CustomRunnerCommand) != "" {
			return cfg.CustomRunnerCommand
		}
		return "my-agent --prompt {prompt_file} --vault {vault_path}"
	default:
		return fmt.Sprintf("claude -p - --add-dir %s", vault)
	}
}

func abbreviateHomePath(p string) string {
	p = strings.TrimSpace(p)
	if p == "" {
		return ""
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		normP := filepath.ToSlash(p)
		normH := filepath.ToSlash(home)
		if strings.HasPrefix(normP, normH) {
			return "~" + normP[len(normH):]
		}
	}
	return p
}

func formatCharsCompact(n int) string {
	if n >= 1000 {
		return fmt.Sprintf("%.1fk", float64(n)/1000.0)
	}
	return formatIntCompact(n)
}

func formatCommaInt(n int) string {
	s := formatIntCompact(n)
	if len(s) <= 3 {
		return s
	}
	var out []byte
	rem := len(s) % 3
	if rem > 0 {
		out = append(out, s[:rem]...)
		out = append(out, ',')
	}
	for i := rem; i < len(s); i += 3 {
		if i > rem {
			out = append(out, ',')
		}
		out = append(out, s[i:i+3]...)
	}
	return string(out)
}

func formatDurationSec(sec float64) string {
	if sec < 0 {
		sec = 0
	}
	total := int(sec + 0.5)
	m := total / 60
	s := total % 60
	if m > 0 {
		return fmt.Sprintf("%dm%02ds", m, s)
	}
	return fmt.Sprintf("%ds", s)
}

func formatClockDuration(d time.Duration) string {
	if d < 0 {
		d = 0
	}
	total := int(d.Seconds())
	return fmt.Sprintf("%d:%02d", total/60, total%60)
}

func sessionDayLabel(ms int64, now time.Time) string {
	if ms <= 0 {
		return "更早"
	}
	t := time.UnixMilli(ms).Local()
	n := now.Local()
	today := time.Date(n.Year(), n.Month(), n.Day(), 0, 0, 0, 0, n.Location())
	tDay := time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, n.Location())
	diffDays := int(today.Sub(tDay).Hours() / 24)
	switch diffDays {
	case 0:
		return "今天"
	case 1:
		return "昨天"
	default:
		if diffDays > 1 && diffDays < 7 {
			weekdays := [...]string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
			return fmt.Sprintf("%s %02d-%02d", weekdays[t.Weekday()], t.Month(), t.Day())
		}
		return t.Format("01-02")
	}
}

func formatShortTime(ms int64) string {
	if ms <= 0 {
		return "—"
	}
	return time.UnixMilli(ms).Local().Format("15:04")
}

func formatTodayHeaderDate(now time.Time) string {
	weekdays := [...]string{"周日", "周一", "周二", "周三", "周四", "周五", "周六"}
	n := now.Local()
	return fmt.Sprintf("%d 月 %d 日 %s", n.Month(), n.Day(), weekdays[n.Weekday()])
}

func extractWikiSubfolder(relPath string) string {
	p := filepath.ToSlash(relPath)
	if !strings.HasPrefix(p, "10-Wiki/") {
		return ""
	}
	rest := strings.TrimPrefix(p, "10-Wiki/")
	if idx := strings.IndexByte(rest, '/'); idx > 0 {
		return rest[:idx]
	}
	return ""
}

func countPendingInbox(items []memory.InboxItem) int {
	n := 0
	for _, it := range items {
		if it.Status == memory.InboxPending {
			n++
		}
	}
	return n
}

func countLintErrorsAndWarnings(lint *memory.LintReport) (errs, warns, lowConf int) {
	if lint == nil {
		return 0, 0, 0
	}
	errs = len(lint.BrokenLinks)
	warns = len(lint.UnprocessedRaw) + len(lint.OrphanNotes) + len(lint.UnindexedWiki) + len(lint.MissingFrontmatter)
	lowConf = len(lint.LowConfidence)
	if lint.HotLineCount > lint.HotMaxLines && lint.HotMaxLines > 0 {
		errs++
	}
	return errs, warns, lowConf
}

func detectCandidateVaults() []string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return nil
	}
	var out []string
	seen := make(map[string]bool)
	add := func(cand string) {
		cand = strings.TrimSpace(cand)
		if cand == "" {
			return
		}
		if fi, err := os.Stat(cand); err != nil || !fi.IsDir() {
			return
		}
		if seen[cand] {
			return
		}
		seen[cand] = true
		out = append(out, cand)
	}
	add(config.DetectDefaultVaultPath(home))
	for _, sub := range []string{"Documents/Ive4-Vualt", "Documents/LLM-Wiki", "Documents/Obsidian", "Notes"} {
		add(filepath.Join(home, sub))
	}
	return out
}

func countPendingSessionsByLink(links map[string]memory.SessionMemoryLink) int {
	n := 0
	for _, l := range links {
		if l.Status == memory.DistillPending {
			n++
		}
	}
	return n
}

func openNoteInObsidianOrOS(vaultPath, relPath string) error {
	if strings.TrimSpace(vaultPath) == "" || strings.TrimSpace(relPath) == "" {
		return fmt.Errorf("vault path or note path empty")
	}
	full := filepath.Join(vaultPath, filepath.FromSlash(relPath))
	return openOSPath(full)
}

func stripMarkdownSummary(s string) string {
	s = strings.ReplaceAll(s, "```", "")
	s = strings.ReplaceAll(s, "`", "")
	s = strings.ReplaceAll(s, "**", "")
	s = strings.ReplaceAll(s, "##", "")
	s = strings.ReplaceAll(s, "#", "")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.TrimSpace(s)
}

func splitLinesDiff(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	raw = strings.ReplaceAll(raw, "\r\n", "\n")
	return strings.Split(raw, "\n")
}
