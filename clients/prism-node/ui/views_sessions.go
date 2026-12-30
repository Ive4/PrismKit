// SPDX-License-Identifier: MIT
package main

import (
	"fmt"
	"image"
	"image/color"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"gioui.org/font"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"

	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/memory"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

type sessionsViewState struct {
	searchEd       widget.Editor
	searchClearBtn widget.Clickable
	timeBtns       [4]widget.Clickable
	devChipBtn     widget.Clickable
	toolChipBtn    widget.Clickable
	projChipBtn    widget.Clickable
	distillChipBtn widget.Clickable
	resetFilterBtn widget.Clickable

	nodeFilter    string
	toolFilter    string
	projectFilter string
	distillFilter string // "all" | "pending" | "proposed" | "distilled"
	daysFilter    int

	renderDefaultsInit     bool
	lastDefaultRenderMD    bool
	lastDefaultExpandTools bool
	renderMarkdown         bool
	viewMode               string // "chat" | "outline"
	viewModeBtns           [2]widget.Clickable

	sessionList      widget.List
	detailList       widget.List
	filesList        widget.List
	sessionBtns      map[string]*widget.Clickable
	codeCopyBtns     map[string]*widget.Clickable
	codeScrollLists  map[string]*widget.List
	toolExpandBtns   map[string]*widget.Clickable
	toolExpanded     map[string]bool
	turnCopyBtns     map[string]*widget.Clickable
	turnDistillBtns  map[string]*widget.Clickable
	turnHandoffBtns  map[string]*widget.Clickable
	memLinkChipBtns  map[string]*widget.Clickable
	showAllFilesBtn  widget.Clickable
	showAllFiles     bool
	selectedSessID   string
	renderedSessID   string

	distillSessBtn widget.Clickable
	handoffMenuBtn widget.Clickable
	copyMdBtn      widget.Clickable
	openProjDirBtn widget.Clickable

	filterCache SessionFilterCache
	mdCache     *markdownCache

	// Memoized enabled tool filter
	enabledCacheRaw    []string
	enabledCacheSet    map[string]bool
	enabledCacheSorted []string
	enabledCacheJoined string

	// Memoized day-grouped session list rows
	listRowsValid       bool
	listRowsUseAsync    bool
	listRowsVer         uint64
	listRowsDayBucket   int64
	listRowsQueryKey    string
	listRowsNode        string
	listRowsTool        string
	listRowsProject     string
	listRowsDistill     string
	listRowsDays        int
	listRowsEnabled     string
	listRowsItemsLen    int
	listRowsFirstID     string
	listRowsLastID      string
	listRowsFirstUpd    int64
	listRowsLastUpd     int64
	listRowsVaultExists bool
	listRows            []sessionListRow

	// Flattened detailList item cache
	detailItemsValid bool
	detailItemsKey   detailItemsCacheKey
	detailItems      []sessionDetailItem
	toolToggleGen    uint64

	lastRawSearch   string
	debouncedSearch string
	debounceTimer   *time.Timer

	queryMu       sync.Mutex
	queryKey      string
	queryItems    []store.QueryItem
	queryTotal    int
	queryLoading  bool
	queryErr      string
	querySnippets map[string]string
}

func (s *sessionsViewState) init() {
	s.nodeFilter = "all"
	s.toolFilter = "all"
	s.projectFilter = "all"
	s.distillFilter = "all"
	s.viewMode = "chat"
	s.renderMarkdown = true
	s.sessionBtns = make(map[string]*widget.Clickable)
	s.codeCopyBtns = make(map[string]*widget.Clickable)
	s.codeScrollLists = make(map[string]*widget.List)
	s.toolExpandBtns = make(map[string]*widget.Clickable)
	s.toolExpanded = make(map[string]bool)
	s.turnCopyBtns = make(map[string]*widget.Clickable)
	s.turnDistillBtns = make(map[string]*widget.Clickable)
	s.turnHandoffBtns = make(map[string]*widget.Clickable)
	s.memLinkChipBtns = make(map[string]*widget.Clickable)
	s.querySnippets = make(map[string]string)
	s.mdCache = newMarkdownCache()
	s.sessionList.Axis = layout.Vertical
	s.detailList.Axis = layout.Vertical
	s.filesList.Axis = layout.Horizontal
	s.searchEd.SingleLine = true
	s.searchEd.Submit = true
}

func (u *uiWidgets) ensureAsyncQuery(app UIController, key string, filter store.QueryFilter) (items []protocol.CanonicalSession, snippets map[string]string, total int, loading bool, qErr string) {
	s := &u.sessions
	s.queryMu.Lock()
	sameKey := s.queryKey == key
	if !sameKey {
		s.queryKey = key
		s.queryLoading = true
		s.queryErr = ""
		s.queryItems = nil
		s.queryTotal = 0
		s.querySnippets = make(map[string]string)
		s.queryMu.Unlock()

		go func(expectedKey string, f store.QueryFilter) {
			res, err := app.QuerySessions(f)
			s.queryMu.Lock()
			if s.queryKey == expectedKey {
				s.queryLoading = false
				if err != nil {
					s.queryErr = err.Error()
					s.queryItems = nil
					s.queryTotal = 0
					s.querySnippets = make(map[string]string)
				} else {
					s.queryErr = ""
					s.queryItems = res.Items
					s.queryTotal = res.TotalMatched
					snips := make(map[string]string, len(res.Items))
					for _, it := range res.Items {
						if it.Snippet != "" {
							snips[it.Session.GlobalID] = it.Snippet
						}
					}
					s.querySnippets = snips
				}
			}
			s.queryMu.Unlock()
			u.requestInvalidate()
		}(key, filter)

		s.queryMu.Lock()
	}
	out := make([]protocol.CanonicalSession, len(s.queryItems))
	for i, it := range s.queryItems {
		out[i] = it.Session
	}
	snips := make(map[string]string, len(s.querySnippets))
	for k, v := range s.querySnippets {
		snips[k] = v
	}
	total = s.queryTotal
	loading = s.queryLoading
	qErr = s.queryErr
	s.queryMu.Unlock()
	return out, snips, total, loading, qErr
}

func (u *uiWidgets) updateDebouncedSearch(gtx layout.Context) string {
	s := &u.sessions
	submitted := uiEditorSubmitted(gtx, &s.searchEd)
	if s.searchClearBtn.Clicked(gtx) {
		s.searchEd.SetText("")
		submitted = true
	}
	raw := strings.TrimSpace(s.searchEd.Text())
	if raw == "" || submitted {
		if s.debounceTimer != nil {
			s.debounceTimer.Stop()
			s.debounceTimer = nil
		}
		s.queryMu.Lock()
		s.lastRawSearch = raw
		s.debouncedSearch = raw
		s.queryMu.Unlock()
		return raw
	}
	s.queryMu.Lock()
	if raw != s.lastRawSearch {
		s.lastRawSearch = raw
		if s.debounceTimer != nil {
			s.debounceTimer.Stop()
		}
		target := raw
		s.debounceTimer = time.AfterFunc(150*time.Millisecond, func() {
			s.queryMu.Lock()
			if s.lastRawSearch == target {
				s.debouncedSearch = target
			}
			s.queryMu.Unlock()
			u.requestInvalidate()
		})
	}
	current := s.debouncedSearch
	s.queryMu.Unlock()
	return current
}

func (s *sessionsViewState) resetForSession(newID string) {
	if s.renderedSessID == newID {
		return
	}
	s.renderedSessID = newID
	s.showAllFiles = false
	s.detailList.Position = layout.Position{}
	clear(s.codeCopyBtns)
	clear(s.codeScrollLists)
	clear(s.toolExpandBtns)
	clear(s.toolExpanded)
	clear(s.turnCopyBtns)
	clear(s.turnDistillBtns)
	clear(s.turnHandoffBtns)
	clear(s.memLinkChipBtns)
	s.detailItemsValid = false
	s.detailItems = nil
	s.toolToggleGen++
}

func (s *sessionsViewState) cachedEnabledTools(raw []string) (map[string]bool, []string, string) {
	same := s.enabledCacheSet != nil && len(raw) == len(s.enabledCacheRaw)
	if same {
		for i := range raw {
			if raw[i] != s.enabledCacheRaw[i] {
				same = false
				break
			}
		}
	}
	if same {
		return s.enabledCacheSet, s.enabledCacheSorted, s.enabledCacheJoined
	}
	rawCopy := make([]string, len(raw))
	copy(rawCopy, raw)
	set := make(map[string]bool, len(raw))
	sorted := make([]string, 0, len(raw))
	for _, t := range raw {
		k := strings.ToLower(strings.TrimSpace(t))
		if k == "" || set[k] {
			continue
		}
		set[k] = true
		sorted = append(sorted, k)
	}
	sort.Strings(sorted)
	joined := strings.Join(sorted, ",")
	s.enabledCacheRaw = rawCopy
	s.enabledCacheSet = set
	s.enabledCacheSorted = sorted
	s.enabledCacheJoined = joined
	return set, sorted, joined
}

func localDayBucket(now time.Time) int64 {
	y, m, d := now.Local().Date()
	return int64(y*10000 + int(m)*100 + d)
}

func (s *sessionsViewState) cachedListRows(
	useAsync bool,
	ver uint64,
	queryKey string,
	vaultExists bool,
	enabledJoined string,
	filtered []protocol.CanonicalSession,
	now time.Time,
) []sessionListRow {
	dayBucket := localDayBucket(now)
	firstID, lastID := "", ""
	var firstUpd, lastUpd int64
	if n := len(filtered); n > 0 {
		firstID = filtered[0].GlobalID
		lastID = filtered[n-1].GlobalID
		firstUpd = filtered[0].UpdatedAtMs
		lastUpd = filtered[n-1].UpdatedAtMs
	}
	if s.listRowsValid &&
		s.listRowsUseAsync == useAsync &&
		s.listRowsVer == ver &&
		s.listRowsDayBucket == dayBucket &&
		s.listRowsQueryKey == queryKey &&
		s.listRowsNode == s.nodeFilter &&
		s.listRowsTool == s.toolFilter &&
		s.listRowsProject == s.projectFilter &&
		s.listRowsDistill == s.distillFilter &&
		s.listRowsDays == s.daysFilter &&
		s.listRowsEnabled == enabledJoined &&
		s.listRowsVaultExists == vaultExists &&
		s.listRowsItemsLen == len(filtered) &&
		s.listRowsFirstID == firstID &&
		s.listRowsLastID == lastID &&
		s.listRowsFirstUpd == firstUpd &&
		s.listRowsLastUpd == lastUpd {
		return s.listRows
	}
	rows := make([]sessionListRow, 0, len(filtered)+8)
	lastDay := ""
	for _, it := range filtered {
		dl := sessionDayLabel(it.UpdatedAtMs, now)
		if dl != lastDay {
			rows = append(rows, sessionListRow{isHeader: true, dayLabel: dl})
			lastDay = dl
		}
		rows = append(rows, sessionListRow{session: it})
	}
	s.listRowsValid = true
	s.listRowsUseAsync = useAsync
	s.listRowsVer = ver
	s.listRowsDayBucket = dayBucket
	s.listRowsQueryKey = queryKey
	s.listRowsNode = s.nodeFilter
	s.listRowsTool = s.toolFilter
	s.listRowsProject = s.projectFilter
	s.listRowsDistill = s.distillFilter
	s.listRowsDays = s.daysFilter
	s.listRowsEnabled = enabledJoined
	s.listRowsVaultExists = vaultExists
	s.listRowsItemsLen = len(filtered)
	s.listRowsFirstID = firstID
	s.listRowsLastID = lastID
	s.listRowsFirstUpd = firstUpd
	s.listRowsLastUpd = lastUpd
	s.listRows = rows
	return rows
}

type detailItemKind int

const (
	detailItemMemoryBanner detailItemKind = iota
	detailItemTouchedFiles
	detailItemOutlineCard
	detailItemEmptyTurns
	detailItemTurnHeader
	detailItemUserText
	detailItemAssistantPlain
	detailItemAssistantMDBlock
	detailItemCodeHeader
	detailItemCodeChunk
	detailItemToolToggle
	detailItemToolLine
	detailItemTurnFooter
)

type detailItemsCacheKey struct {
	sessionID      string
	turnCount      int
	totalContentFP uint64
	renderMD       bool
	viewMode       string
	hasVault       bool
	hasFiles       bool
	expandDefault  bool
	toolToggleGen  uint64
}

type sessionDetailItem struct {
	kind      detailItemKind
	turnIdx   int
	turnNum   int
	isTurnTop bool
	isTurnBot bool
	topPad    unit.Dp
	botPad    unit.Dp
	gapAfter  unit.Dp
	isFirst   bool
	isLast    bool

	showBotAvatar bool
	blockIdx      int
	md            mdBlock
	codeKey       string
	chunkText     string
	chunkIdx      int
	chunkTotal    int

	toolLine      string
	toolCount     int
	toolExpanded  bool
	isFirstToolLn bool
	isLastToolLn  bool
}

func computeDetailContentFP(turns []protocol.CanonicalTurn) uint64 {
	const (
		offset64 uint64 = 14695981039346656037
		prime64  uint64 = 1099511628211
	)
	h := offset64
	mixU64 := func(v uint64) {
		h ^= v
		h *= prime64
	}
	for _, t := range turns {
		mixU64(uint64(t.TurnIndex))
		mixU64(uint64(len(t.UserText)))
		mixU64(fastContentFingerprint(t.UserText))
		mixU64(uint64(len(t.AssistantText)))
		mixU64(fastContentFingerprint(t.AssistantText))
		mixU64(uint64(len(t.ToolSummary)))
	}
	return h
}

func (s *sessionsViewState) buildDetailItems(
	detail *protocol.CanonicalSession,
	cfg config.NodeConfig,
	vaultReady bool,
) []sessionDetailItem {
	key := detailItemsCacheKey{
		sessionID:      detail.GlobalID,
		turnCount:      len(detail.Turns),
		totalContentFP: computeDetailContentFP(detail.Turns),
		renderMD:       s.renderMarkdown,
		viewMode:       s.viewMode,
		hasVault:       vaultReady,
		hasFiles:       len(detail.TouchedFiles) > 0,
		expandDefault:  cfg.DefaultExpandToolSummary,
		toolToggleGen:  s.toolToggleGen,
	}
	if s.detailItemsValid && s.detailItemsKey == key {
		return s.detailItems
	}

	items := make([]sessionDetailItem, 0, len(detail.Turns)*4+4)
	if vaultReady {
		items = append(items, sessionDetailItem{
			kind:     detailItemMemoryBanner,
			gapAfter: unit.Dp(12),
		})
	}
	if len(detail.TouchedFiles) > 0 {
		items = append(items, sessionDetailItem{
			kind:     detailItemTouchedFiles,
			gapAfter: unit.Dp(12),
		})
	}
	if s.viewMode == "outline" {
		items = append(items, sessionDetailItem{
			kind:     detailItemOutlineCard,
			gapAfter: unit.Dp(12),
		})
	} else if len(detail.Turns) == 0 {
		items = append(items, sessionDetailItem{
			kind:     detailItemEmptyTurns,
			gapAfter: unit.Dp(12),
		})
	} else {
		for ti, turn := range detail.Turns {
			toolKey := fmt.Sprintf("%s:%d", detail.GlobalID, turn.TurnIndex)
			toggled := s.toolExpanded[toolKey]
			isToolsExpanded := toggled
			if cfg.DefaultExpandToolSummary {
				isToolsExpanded = !toggled
			}

			items = append(items, sessionDetailItem{
				kind:      detailItemTurnHeader,
				turnIdx:   ti,
				turnNum:   turn.TurnIndex,
				isTurnTop: true,
				topPad:    unit.Dp(10),
			})

			if strings.TrimSpace(turn.UserText) != "" {
				items = append(items, sessionDetailItem{
					kind:    detailItemUserText,
					turnIdx: ti,
					turnNum: turn.TurnIndex,
					topPad:  unit.Dp(6),
				})
			}

			if strings.TrimSpace(turn.AssistantText) != "" {
				if s.renderMarkdown {
					blocks := s.mdCache.getOrParse(detail.GlobalID, turn.TurnIndex, "assistant", turn.AssistantText)
					for bi, b := range blocks {
						topPad := unit.Dp(0)
						botPad := unit.Dp(8)
						if bi == 0 {
							topPad = unit.Dp(10)
						}
						if bi == len(blocks)-1 {
							botPad = 0
						} else if b.kind == mdListItem && blocks[bi+1].kind == mdListItem {
							botPad = unit.Dp(4)
						}
						if b.kind != mdCodeBlock {
							items = append(items, sessionDetailItem{
								kind:          detailItemAssistantMDBlock,
								turnIdx:       ti,
								turnNum:       turn.TurnIndex,
								topPad:        topPad,
								botPad:        botPad,
								showBotAvatar: bi == 0,
								blockIdx:      bi,
								md:            b,
							})
							continue
						}
						codeKey := fmt.Sprintf("%s:%d:assistant:code:%d", detail.GlobalID, turn.TurnIndex, bi)
						chunks := b.codeChunks()
						items = append(items, sessionDetailItem{
							kind:          detailItemCodeHeader,
							turnIdx:       ti,
							turnNum:       turn.TurnIndex,
							topPad:        topPad,
							showBotAvatar: bi == 0,
							blockIdx:      bi,
							md:            b,
							codeKey:       codeKey,
							chunkTotal:    len(chunks),
						})
						for ci, ch := range chunks {
							cBot := unit.Dp(0)
							if ci == len(chunks)-1 {
								cBot = botPad
							}
							items = append(items, sessionDetailItem{
								kind:       detailItemCodeChunk,
								turnIdx:    ti,
								turnNum:    turn.TurnIndex,
								botPad:     cBot,
								blockIdx:   bi,
								codeKey:    codeKey,
								chunkText:  ch,
								chunkIdx:   ci,
								chunkTotal: len(chunks),
							})
						}
					}
				} else {
					items = append(items, sessionDetailItem{
						kind:          detailItemAssistantPlain,
						turnIdx:       ti,
						turnNum:       turn.TurnIndex,
						topPad:        unit.Dp(10),
						showBotAvatar: true,
					})
				}
			}

			if len(turn.ToolSummary) > 0 {
				items = append(items, sessionDetailItem{
					kind:         detailItemToolToggle,
					turnIdx:      ti,
					turnNum:      turn.TurnIndex,
					topPad:       unit.Dp(8),
					toolCount:    len(turn.ToolSummary),
					toolExpanded: isToolsExpanded,
				})
				if isToolsExpanded {
					for li, summary := range turn.ToolSummary {
						tTop := unit.Dp(0)
						if li == 0 {
							tTop = unit.Dp(4)
						}
						items = append(items, sessionDetailItem{
							kind:          detailItemToolLine,
							turnIdx:       ti,
							turnNum:       turn.TurnIndex,
							topPad:        tTop,
							toolLine:      summary,
							isFirstToolLn: li == 0,
							isLastToolLn:  li == len(turn.ToolSummary)-1,
						})
					}
				}
			}

			items = append(items, sessionDetailItem{
				kind:      detailItemTurnFooter,
				turnIdx:   ti,
				turnNum:   turn.TurnIndex,
				isTurnBot: true,
				botPad:    unit.Dp(14),
				gapAfter:  unit.Dp(12),
			})
		}
	}

	if len(items) > 0 {
		items[0].isFirst = true
		last := len(items) - 1
		items[last].isLast = true
		items[last].gapAfter = unit.Dp(28)
	}
	s.detailItemsValid = true
	s.detailItemsKey = key
	s.detailItems = items
	return items
}

func drawCardSlice(gtx layout.Context, sizeRadiusDp unit.Dp, bg, border color.NRGBA, borderDp float32, isTop, isBottom bool, content layout.Widget) layout.Dimensions {
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			sz := gtx.Constraints.Min
			if sz.X <= 0 || sz.Y <= 0 {
				return layout.Dimensions{Size: sz}
			}
			if isTop && isBottom {
				if bg.A > 0 {
					fillRoundedRect(gtx, sz, sizeRadiusDp, bg)
				}
				if border.A > 0 && borderDp > 0 {
					strokeRoundedRect(gtx, sz, sizeRadiusDp, border, borderDp)
				}
				return layout.Dimensions{Size: sz}
			}
			r := gtx.Dp(sizeRadiusDp)
			defer clip.Rect{Max: sz}.Push(gtx.Ops).Pop()
			var drawSz image.Point
			switch {
			case isTop:
				drawSz = image.Pt(sz.X, sz.Y+r)
			case isBottom:
				defer op.Offset(image.Pt(0, -r)).Push(gtx.Ops).Pop()
				drawSz = image.Pt(sz.X, sz.Y+r)
			default:
				defer op.Offset(image.Pt(0, -r)).Push(gtx.Ops).Pop()
				drawSz = image.Pt(sz.X, sz.Y+2*r)
			}
			if bg.A > 0 {
				fillRoundedRect(gtx, drawSz, sizeRadiusDp, bg)
			}
			if border.A > 0 && borderDp > 0 {
				strokeRoundedRect(gtx, drawSz, sizeRadiusDp, border, borderDp)
			}
			return layout.Dimensions{Size: sz}
		},
		content,
	)
}

type sessionListRow struct {
	isHeader bool
	dayLabel string
	session  protocol.CanonicalSession
}

func (u *uiWidgets) layoutSessions(gtx layout.Context, th *material.Theme, p Palette, app UIController, memSnap MemorySnapshot) layout.Dimensions {
	cfg := app.Config()
	id := app.Identity()
	s := &u.sessions

	queryText := u.updateDebouncedSearch(gtx)

	timeDays := [4]int{0, 1, 7, 30}
	for i, d := range timeDays {
		if s.timeBtns[i].Clicked(gtx) {
			s.daysFilter = d
		}
	}
	if s.devChipBtn.Clicked(gtx) {
		u.openDropdown(dropdownSessDevice)
	}
	if s.toolChipBtn.Clicked(gtx) {
		u.openDropdown(dropdownSessTool)
	}
	if s.projChipBtn.Clicked(gtx) {
		u.openDropdown(dropdownSessProject)
	}
	if s.distillChipBtn.Clicked(gtx) {
		u.openDropdown(dropdownSessDistill)
	}
	if s.resetFilterBtn.Clicked(gtx) {
		s.searchEd.SetText("")
		s.daysFilter = 0
		s.nodeFilter = "all"
		s.toolFilter = "all"
		s.projectFilter = "all"
		s.distillFilter = "all"
	}

	useAsyncFTS := queryText != "" || cfg.SyncMode == config.SyncLiveQueryOnly
	var (
		filtered     []protocol.CanonicalSession
		snippets     map[string]string
		totalMatched int
		queryLoading bool
		queryErr     string
	)
	enabledSet, _, enabledJoined := s.cachedEnabledTools(cfg.EnabledTools)
	ver := app.SessionsVersion()
	queryKey := ""

	if useAsyncFTS {
		var sinceMs int64
		if s.daysFilter > 0 {
			sinceMs = time.Now().UnixMilli() - int64(s.daysFilter)*86_400_000
		}
		nodeID := ""
		switch s.nodeFilter {
		case "", "all":
			nodeID = ""
		case "local":
			nodeID = id.NodeID
		default:
			nodeID = s.nodeFilter
		}
		var tools []string
		if s.toolFilter != "" && !strings.EqualFold(s.toolFilter, "all") {
			tools = []string{strings.ToLower(s.toolFilter)}
		}
		proj := ""
		if s.projectFilter != "" && !strings.EqualFold(s.projectFilter, "all") {
			proj = s.projectFilter
		}
		dayBucket := int64(0)
		if s.daysFilter > 0 {
			dayBucket = time.Now().Unix() / 300
		}
		queryKey = fmt.Sprintf("v=%d|mode=%s|q=%s|n=%s|t=%s|en=%s|p=%s|d=%d|b=%d",
			ver, cfg.SyncMode, queryText, nodeID, s.toolFilter, enabledJoined, proj, s.daysFilter, dayBucket)
		filter := store.QueryFilter{
			Query:   queryText,
			NodeID:  nodeID,
			Tools:   tools,
			Project: proj,
			SinceMs: sinceMs,
			Limit:   200,
		}
		var rawItems []protocol.CanonicalSession
		rawItems, snippets, totalMatched, queryLoading, queryErr = u.ensureAsyncQuery(app, queryKey, filter)
		filtered = make([]protocol.CanonicalSession, 0, len(rawItems))
		for _, it := range rawItems {
			tl := strings.ToLower(it.Tool)
			ol := strings.ToLower(it.ViaOrchestrator)
			if tl == protocol.ToolCustom || enabledSet[tl] || (ol != "" && enabledSet[ol]) {
				filtered = append(filtered, it)
			}
		}
		totalMatched = len(filtered)
	} else {
		filtered = s.filterCache.FilterFull(
			ver,
			app.SessionSummaries,
			s.nodeFilter,
			id.NodeID,
			"",
			s.toolFilter,
			cfg.EnabledTools,
			s.projectFilter,
			s.daysFilter,
			time.Now(),
		)
		totalMatched = len(filtered)
	}

	// Filter by distillation status if Vault ready and filter set.
	if memSnap.Status.VaultExists && s.distillFilter != "" && s.distillFilter != "all" {
		out := make([]protocol.CanonicalSession, 0, len(filtered))
		for _, it := range filtered {
			st := memSnap.SessionLinks[it.GlobalID].Status
			if st == "" {
				st = memory.DistillPending
			}
			if st == s.distillFilter {
				out = append(out, it)
			}
		}
		filtered = out
		totalMatched = len(filtered)
	}

	var selectedSummary *protocol.CanonicalSession
	for i := range filtered {
		if filtered[i].GlobalID == s.selectedSessID {
			selectedSummary = &filtered[i]
			break
		}
	}
	if selectedSummary == nil && len(filtered) > 0 {
		s.selectedSessID = filtered[0].GlobalID
		s.resetForSession(s.selectedSessID)
		selectedSummary = &filtered[0]
	} else if selectedSummary == nil {
		s.selectedSessID = ""
		s.resetForSession("")
	}

	// Memoized day-grouped rows
	rows := s.cachedListRows(useAsyncFTS, ver, queryKey, memSnap.Status.VaultExists, enabledJoined, filtered, time.Now())

	return layout.Flex{Axis: layout.Horizontal}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return u.layoutSessionListColumn(gtx, th, p, app, cfg, memSnap, rows, snippets, totalMatched, queryText, queryLoading, queryErr)
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			sz := image.Pt(1, gtx.Constraints.Max.Y)
			fillRoundedRect(gtx, sz, 0, p.BorderSubtle)
			return layout.Dimensions{Size: sz}
		}),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return u.layoutSessionDetailPane(gtx, th, p, app, cfg, memSnap, selectedSummary)
		}),
	)
}

func (u *uiWidgets) layoutSessionListColumn(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	memSnap MemorySnapshot,
	rows []sessionListRow,
	snippets map[string]string,
	totalMatched int,
	queryText string,
	queryLoading bool,
	queryErr string,
) layout.Dimensions {
	s := &u.sessions
	w := gtx.Dp(340)
	gtx.Constraints.Min.X = w
	gtx.Constraints.Max.X = w
	fillRoundedRect(gtx, image.Pt(w, gtx.Constraints.Max.Y), 0, p.SurfaceCard)

	devLbl := "设备"
	if s.nodeFilter == "local" {
		devLbl = "本机"
	} else if s.nodeFilter != "all" {
		for _, n := range app.PairedNodes() {
			if n.NodeID == s.nodeFilter {
				devLbl = n.NodeName
				break
			}
		}
	}
	toolLbl := "工具"
	if s.toolFilter != "all" {
		toolLbl = settingsToolName(s.toolFilter)
	}
	projLbl := "项目"
	if s.projectFilter != "all" && s.projectFilter != "" {
		projLbl = s.projectFilter
	}
	distillLbl := "状态"
	switch s.distillFilter {
	case memory.DistillPending:
		distillLbl = "未整理"
	case memory.DistillProposed:
		distillLbl = "已提炼"
	case memory.DistillDistilled:
		distillLbl = "已整理"
	}

	timeBtns := []*widget.Clickable{&s.timeBtns[0], &s.timeBtns[1], &s.timeBtns[2], &s.timeBtns[3]}
	timeIdx := 0
	switch s.daysFilter {
	case 1:
		timeIdx = 1
	case 7:
		timeIdx = 2
	case 30:
		timeIdx = 3
	}
	resultText := fmt.Sprintf("%d 条结果 · 跨 %d 台设备", totalMatched, len(app.PairedNodes())+1)
	if queryLoading {
		resultText = "检索中…"
	}

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: unit.Dp(16), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSearchField(gtx, th, p, &s.searchEd, &s.searchClearBtn, "搜索会话、项目或代码片段")
					}),
					layout.Rigid(layout.Spacer{Height: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawCapsuleSegmented(gtx, th, p, timeBtns, []string{"全部", "今天", "7 天", "30 天"}, timeIdx, 26)
					}),
					layout.Rigid(layout.Spacer{Height: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						filterChips := []layout.Widget{
							func(gtx layout.Context) layout.Dimensions {
								return drawFilterChip(gtx, th, p, &s.devChipBtn, iconNone, devLbl, "", s.nodeFilter != "all", true)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawFilterChip(gtx, th, p, &s.toolChipBtn, iconNone, toolLbl, "", s.toolFilter != "all", true)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawFilterChip(gtx, th, p, &s.projChipBtn, iconNone, projLbl, "", s.projectFilter != "all" && s.projectFilter != "", true)
							},
						}
						if memSnap.Status.VaultExists {
							filterChips = append(filterChips, func(gtx layout.Context) layout.Dimensions {
								return drawFilterChip(gtx, th, p, &s.distillChipBtn, iconNone, distillLbl, "", s.distillFilter != "all", true)
							})
						}
						return drawFlowWrap(gtx, 4, 4, filterChips)
					}),
					layout.Rigid(layout.Spacer{Height: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, resultText, 10.8, font.Normal, p.TextTertiary)
					}),
				)
			})
		}),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			if queryErr != "" {
				return drawEmptyState(gtx, th, p, iconAlert, "检索失败", queryErr, nil)
			}
			if len(rows) == 0 {
				title := "当前筛选下没有会话"
				sub := "试试调整时间范围、设备或工具筛选"
				if queryText != "" {
					title = fmt.Sprintf("没有匹配「%s」的会话", queryText)
				} else if cfg.SyncMode == config.SyncLiveQueryOnly {
					sub = "实时查询模式下请确认已关联设备在线"
				}
				return drawEmptyState(gtx, th, p, iconSearch, title, sub, func(gtx layout.Context) layout.Dimensions {
					return drawPillButton(gtx, th, p, &s.resetFilterBtn, "清除筛选", roleSecondary, true)
				})
			}
			return layout.Inset{Left: unit.Dp(8), Right: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return drawScrollList(gtx, th, p, &s.sessionList, len(rows), func(gtx layout.Context, i int) layout.Dimensions {
					row := rows[i]
					if row.isHeader {
						return layout.Inset{Left: unit.Dp(8), Top: unit.Dp(10), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, row.dayLabel, 10.8, font.Medium, p.TextTertiary)
						})
					}
					sess := row.session
					btn := u.getBtn(s.sessionBtns, sess.GlobalID)
					if btn.Clicked(gtx) && s.selectedSessID != sess.GlobalID {
						s.selectedSessID = sess.GlobalID
						gtx.Execute(op.InvalidateCmd{})
					}
					selected := sess.GlobalID == s.selectedSessID
					snip := ""
					if queryText != "" && snippets != nil {
						snip = snippets[sess.GlobalID]
					}
					link := memSnap.SessionLinks[sess.GlobalID]
					return layout.Inset{Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return u.drawSessionListRowCard(gtx, th, p, btn, sess, selected, snip, memSnap.Status.VaultExists, link)
					})
				})
			})
		}),
	)
}

func (u *uiWidgets) drawSessionListRowCard(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	btn *widget.Clickable,
	sess protocol.CanonicalSession,
	selected bool,
	snippet string,
	vaultReady bool,
	link memory.SessionMemoryLink,
) layout.Dimensions {
	return btn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		if btn.Hovered() {
			pointer.CursorPointer.Add(gtx.Ops)
		}
		bg := color.NRGBA{}
		if selected {
			bg = p.FillSecondary
		} else if btn.Hovered() {
			bg = p.SurfaceCardHover
		}
		title := condStr(strings.TrimSpace(sess.Title) != "", sess.Title, "未命名会话")
		nodeName := condStr(strings.TrimSpace(sess.NodeName) != "", sess.NodeName, "本机")
		wt := font.Medium
		if selected {
			wt = font.SemiBold
		}
		dStatus := link.Status
		if dStatus == "" && vaultReady {
			dStatus = memory.DistillPending
		}

		return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 8, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				var kids []layout.FlexChild
				kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, title, 12.6, wt, p.TextPrimary)
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineMono(gtx, th, formatShortTime(sess.UpdatedAtMs), 10.5, font.Normal, p.TextTertiary)
						}),
					)
				}))
				if snippet != "" {
					kids = append(kids,
						layout.Rigid(layout.Spacer{Height: 2}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, snippet, 11, font.Normal, p.TextSecondary)
						}),
					)
				}
				kids = append(kids,
					layout.Rigid(layout.Spacer{Height: 4}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						meta := []layout.FlexChild{
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawToolMark(gtx, th, p, sess.Tool, 16) }),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, settingsToolName(sess.Tool), 10.6, font.Normal, p.TextTertiary)
							}),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDot(gtx, 2.5, p.TextTertiary) }),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, nodeName, 10.6, font.Normal, p.TextTertiary)
							}),
							layout.Flexed(1, drawFlexSpacer),
						}
						if vaultReady {
							meta = append(meta, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawDistillStateDot(gtx, th, p, dStatus, len(link.InboxIDs))
							}))
						}
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, meta...)
					}),
				)
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
			})
		})
	})
}

func (u *uiWidgets) layoutSessionDetailPane(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	memSnap MemorySnapshot,
	selectedSummary *protocol.CanonicalSession,
) layout.Dimensions {
	s := &u.sessions
	if selectedSummary == nil {
		return drawEmptyState(gtx, th, p, iconChat, "选择一条会话", "查看完整对话、提炼记忆或复制跨机接力 Prompt", nil)
	}
	detail := selectedSummary
	if full, ok := app.LoadSessionDetail(selectedSummary.GlobalID); ok && full != nil {
		detail = full
	}
	// Ensures scroll position & per-session widget maps reset even when selectedSessID
	// is changed externally (e.g. openSessionByID from another page).
	s.resetForSession(detail.GlobalID)

	if s.distillSessBtn.Clicked(gtx) {
		u.openDistillSheet(*detail, nil)
	}
	if s.handoffMenuBtn.Clicked(gtx) {
		u.openDropdown(dropdownSessHandoff)
	}
	if s.copyMdBtn.Clicked(gtx) {
		u.copyText(gtx, app, formatSessionMarkdownWithConfig(*detail, cfg), "已复制整理版 Markdown")
	}
	if s.openProjDirBtn.Clicked(gtx) {
		if strings.TrimSpace(detail.ProjectPath) == "" {
			app.ShowErrorToast("项目路径在本机不存在")
		} else if err := revealOSPath(detail.ProjectPath); err != nil {
			app.ShowErrorToast("项目路径在本机不存在")
		}
	}
	if s.viewModeBtns[0].Clicked(gtx) {
		s.viewMode = "chat"
	}
	if s.viewModeBtns[1].Clicked(gtx) {
		s.viewMode = "outline"
	}
	if s.showAllFilesBtn.Clicked(gtx) {
		s.showAllFiles = !s.showAllFiles
	}

	link := memSnap.SessionLinks[detail.GlobalID]

	// Detail header (sticky)
	header := func(gtx layout.Context) layout.Dimensions {
		activeView := 0
		if s.viewMode == "outline" {
			activeView = 1
		}
		vBtns := []*widget.Clickable{&s.viewModeBtns[0], &s.viewModeBtns[1]}
		crumb := condStr(detail.ProjectName != "", detail.ProjectName, "—")
		if detail.GitBranch != "" {
			crumb += " / " + detail.GitBranch
		}
		return drawSurfaceBoxStroke(gtx, p.SurfaceBase, color.NRGBA{}, 0, 0, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(26), Right: unit.Dp(26), Top: unit.Dp(18), Bottom: unit.Dp(12)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconFolder, 11.5, p.TextTertiary) }),
							layout.Rigid(layout.Spacer{Width: 5}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineMono(gtx, th, crumb, 10.8, font.Normal, p.TextTertiary)
							}),
						)
					}),
					layout.Rigid(layout.Spacer{Height: 5}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawBodyLabel(gtx, th, condStr(strings.TrimSpace(detail.Title) != "", detail.Title, "未命名会话"), 18, font.SemiBold, p.TextPrimary, 1.36, 2)
					}),
					layout.Rigid(layout.Spacer{Height: 6}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						metaItems := []layout.Widget{
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawToolMark(gtx, th, p, detail.Tool, 16) }),
									layout.Rigid(layout.Spacer{Width: 5}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, settingsToolName(detail.Tool), 11.5, font.Normal, p.TextSecondary)
									}),
								)
							},
							func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, platformVecIcon(detail.Platform), 12.5, p.TextTertiary) }),
									layout.Rigid(layout.Spacer{Width: 4}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, condStr(detail.NodeName != "", detail.NodeName, "本机"), 11.5, font.Normal, p.TextSecondary)
									}),
								)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 轮", detail.TurnCount), 11.5, font.Normal, p.TextSecondary)
							},
							func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, formatFullMs(detail.UpdatedAtMs), 11.5, font.Normal, p.TextSecondary)
							},
						}
						return drawFlowWrap(gtx, 12, 4, metaItems)
					}),
					layout.Rigid(layout.Spacer{Height: 12}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						var leftActs []layout.FlexChild
						if memSnap.Status.VaultExists {
							leftActs = append(leftActs,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawIconPillButton(gtx, th, p, &s.distillSessBtn, iconSparkles, "提炼到记忆", rolePrimary, true)
								}),
								layout.Rigid(layout.Spacer{Width: 6}.Layout),
							)
						}
						leftActs = append(leftActs,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.handoffMenuBtn, iconRelay, "接力", roleSecondary, true)
							}),
							layout.Rigid(layout.Spacer{Width: 6}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawIconPillButton(gtx, th, p, &s.copyMdBtn, iconCopy, "Markdown", roleQuiet, true)
							}),
							layout.Rigid(layout.Spacer{Width: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawTinyIconBtn(gtx, p, &s.openProjDirBtn, iconFolder, p.TextSecondary)
							}),
						)
						seg := func(gtx layout.Context) layout.Dimensions {
							return drawCapsuleSegmented(gtx, th, p, vBtns, []string{"对话", "大纲"}, activeView, 26)
						}
						// Wrap segmented control cleanly onto its own right-aligned row on narrow panes
						// (e.g. 980dp window at 150% DPI) so neither side clips off the viewport edge.
						if gtx.Constraints.Max.X < gtx.Dp(430) {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx, leftActs...)
								}),
								layout.Rigid(layout.Spacer{Height: 8}.Layout),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, drawFlexSpacer),
										layout.Rigid(seg),
									)
								}),
							)
						}
						acts := append(leftActs,
							layout.Flexed(1, drawFlexSpacer),
							layout.Rigid(seg),
						)
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, acts...)
					}),
				)
			})
		})
	}

	// Build cached flattened detailList items (virtualized at block & code-chunk granularity).
	items := s.buildDetailItems(detail, cfg, memSnap.Status.VaultExists)

	return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
		layout.Rigid(header),
		layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
		layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
			return drawScrollList(gtx, th, p, &s.detailList, len(items), func(gtx layout.Context, i int) layout.Dimensions {
				item := items[i]
				top := unit.Dp(0)
				if item.isFirst {
					top = unit.Dp(14)
				}
				return layout.Inset{Left: unit.Dp(26), Right: unit.Dp(26), Top: top, Bottom: item.gapAfter}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return u.drawSessionDetailItem(gtx, th, p, app, cfg, *detail, link, memSnap.Status.VaultExists, item)
				})
			})
		}),
	)
}

func (u *uiWidgets) drawSessionMemoryBanner(gtx layout.Context, th *material.Theme, p Palette, sess protocol.CanonicalSession, link memory.SessionMemoryLink) layout.Dimensions {
	s := &u.sessions
	status := link.Status
	if status == "" {
		status = memory.DistillPending
	}
	switch status {
	case memory.DistillProposed:
		var chipWidgets []layout.Widget
		for i, id := range link.InboxIDs {
			if i >= 4 {
				break
			}
			id := id
			btn := u.getBtn(s.memLinkChipBtns, "ib:"+id)
			if btn.Clicked(gtx) {
				u.openInboxByID(id, "")
			}
			chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
				return drawLinkChip(gtx, th, p, btn, iconInbox, id, false)
			})
		}
		return drawCard(gtx, p, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconInbox, 14, p.StatusCheckText) }),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, fmt.Sprintf("已提炼 %d 条到收件箱", len(link.InboxIDs)), 12, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(layout.Spacer{Height: 4}.Layout),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawFlowWrap(gtx, 5, 5, chipWidgets)
							}),
						)
					}),
				)
			})
		})
	case memory.DistillDistilled:
		var chipWidgets []layout.Widget
		for i, np := range link.NotePaths {
			if i >= 4 {
				break
			}
			np := np
			lbl := np
			if i < len(link.NoteTitles) && link.NoteTitles[i] != "" {
				lbl = link.NoteTitles[i]
			}
			btn := u.getBtn(s.memLinkChipBtns, "note:"+np)
			if btn.Clicked(gtx) {
				u.openNoteByPath(np)
			}
			chipWidgets = append(chipWidgets, func(gtx layout.Context) layout.Dimensions {
				return drawLinkChip(gtx, th, p, btn, iconDoc, lbl, false)
			})
		}
		return drawCard(gtx, p, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconBook, 14, p.StatusSafeText) }),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						kids := []layout.FlexChild{
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "已整理进知识库", 12, font.SemiBold, p.TextPrimary)
							}),
						}
						if len(chipWidgets) > 0 {
							kids = append(kids, layout.Rigid(layout.Spacer{Height: 4}.Layout), layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawFlowWrap(gtx, 5, 5, chipWidgets)
							}))
						}
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
					}),
				)
			})
		})
	default:
		btn := u.getBtn(s.memLinkChipBtns, "distill:"+sess.GlobalID)
		if btn.Clicked(gtx) {
			u.openDistillSheet(sess, nil)
		}
		return drawCard(gtx, p, 10, func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Left: unit.Dp(12), Right: unit.Dp(12), Top: unit.Dp(10), Bottom: unit.Dp(10)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, iconSparkles, 14, p.StatusInfoText) }),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "尚未整理", 12, font.SemiBold, p.TextPrimary)
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawSingleLineLabel(gtx, th, "下次「今日整理」时由 Agent 读取这条会话；也可以先手动提炼要点。", 11.2, font.Normal, p.TextSecondary)
							}),
						)
					}),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawPillButton(gtx, th, p, btn, "提炼要点", roleQuiet, true)
					}),
				)
			})
		})
	}
}

func (u *uiWidgets) drawSessionOutlineCard(gtx layout.Context, th *material.Theme, p Palette, sess protocol.CanonicalSession) layout.Dimensions {
	var kids []layout.FlexChild
	kids = append(kids, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
		return drawCardHead(gtx, th, p, "L2 大纲", fmt.Sprintf("与 prism-sessions outline 输出一致 · %d 轮", len(sess.Turns)), nil)
	}))
	for _, t := range sess.Turns {
		t := t
		uLine := strings.TrimSpace(strings.ReplaceAll(t.UserText, "\n", " "))
		aLine := stripMarkdownSummary(t.AssistantText)
		if len([]rune(aLine)) > 96 {
			aLine = string([]rune(aLine)[:96]) + "…"
		}
		kids = append(kids,
			layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawDivider(gtx, p) }),
			layout.Rigid(func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(16), Right: unit.Dp(16), Top: unit.Dp(8), Bottom: unit.Dp(8)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return layout.Flex{Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.X = gtx.Dp(26)
							return drawSingleLineMono(gtx, th, fmt.Sprintf("%02d", t.TurnIndex), 11, font.Medium, p.TextTertiary)
						}),
						layout.Rigid(layout.Spacer{Width: 8}.Layout),
						layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
							return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, uLine, 12.2, font.Medium, p.TextPrimary)
								}),
								layout.Rigid(func(gtx layout.Context) layout.Dimensions {
									return drawSingleLineLabel(gtx, th, aLine, 11.2, font.Normal, p.TextTertiary)
								}),
							)
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 工具", len(t.ToolSummary)), 10.8, font.Normal, p.TextTertiary)
						}),
					)
				})
			}),
		)
	}
	return drawCard(gtx, p, 14, func(gtx layout.Context) layout.Dimensions {
		return layout.Flex{Axis: layout.Vertical}.Layout(gtx, kids...)
	})
}

func crossPlatformShortFilePath(raw string, maxComponents int) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	parts := strings.FieldsFunc(trimmed, func(r rune) bool {
		return r == '/' || r == '\\'
	})
	if len(parts) == 0 {
		return trimmed
	}
	if maxComponents < 1 {
		maxComponents = 1
	}
	if len(parts) > maxComponents {
		parts = parts[len(parts)-maxComponents:]
	}
	return strings.Join(parts, "/")
}

func crossPlatformBase(raw string) string {
	return crossPlatformShortFilePath(raw, 1)
}

func crossPlatformStem(raw string) string {
	base := crossPlatformBase(raw)
	if idx := strings.LastIndexByte(base, '.'); idx > 0 {
		return base[:idx]
	}
	return base
}

func (u *uiWidgets) drawTouchedFilesRow(gtx layout.Context, th *material.Theme, p Palette, files []string) layout.Dimensions {
	s := &u.sessions
	limit := 4
	if s.showAllFiles || len(files) < limit {
		limit = len(files)
	}
	visible := files[:limit]
	hidden := len(files) - len(visible)
	chips := make([]layout.Widget, 0, 2+len(visible))
	chips = append(chips, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			return drawSingleLineLabel(gtx, th, fmt.Sprintf("涉及文件 %d", len(files)), 11, font.Medium, p.TextTertiary)
		})
	})
	for _, raw := range visible {
		raw := raw
		short := crossPlatformShortFilePath(raw, 2)
		if short == "" {
			short = raw
		}
		chips = append(chips, func(gtx layout.Context) layout.Dimensions {
			maxChipW := gtx.Dp(240)
			gtx.Constraints.Min = image.Point{}
			if gtx.Constraints.Max.X <= 0 || gtx.Constraints.Max.X > maxChipW {
				gtx.Constraints.Max.X = maxChipW
			}
			return drawSurfaceBoxStroke(gtx, p.FillSecondary, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
				return layout.Inset{Left: unit.Dp(7), Right: unit.Dp(7), Top: unit.Dp(2.5), Bottom: unit.Dp(2.5)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawSingleLineMono(gtx, th, short, 10.5, font.Normal, p.TextSecondary)
				})
			})
		})
	}
	if len(files) > 4 {
		lbl := fmt.Sprintf("展开其余 %d 个", hidden)
		if s.showAllFiles {
			lbl = "收起"
		}
		chips = append(chips, func(gtx layout.Context) layout.Dimensions {
			return drawLinkButton(gtx, th, p, &s.showAllFilesBtn, lbl)
		})
	}
	return drawFlowWrap(gtx, 5, 5, chips)
}

func drawRoleAvatar(gtx layout.Context, bg, fg color.NRGBA, icon vecIcon) layout.Dimensions {
	sz := image.Pt(gtx.Dp(22), gtx.Dp(22))
	fillRoundedRect(gtx, sz, 11, bg)
	gtx.Constraints.Min = sz
	gtx.Constraints.Max = sz
	return layout.Center.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return drawVecIcon(gtx, icon, 12, fg)
	})
}

func (u *uiWidgets) drawSessionDetailItem(
	gtx layout.Context,
	th *material.Theme,
	p Palette,
	app UIController,
	cfg config.NodeConfig,
	sess protocol.CanonicalSession,
	link memory.SessionMemoryLink,
	vaultReady bool,
	item sessionDetailItem,
) layout.Dimensions {
	s := &u.sessions
	switch item.kind {
	case detailItemMemoryBanner:
		return u.drawSessionMemoryBanner(gtx, th, p, sess, link)
	case detailItemTouchedFiles:
		return u.drawTouchedFilesRow(gtx, th, p, sess.TouchedFiles)
	case detailItemOutlineCard:
		return u.drawSessionOutlineCard(gtx, th, p, sess)
	case detailItemEmptyTurns:
		return drawEmptyState(gtx, th, p, iconChat, "正在加载对话详情或无文本回合", "", nil)
	case detailItemTurnFooter:
		return drawCardSlice(gtx, 14, p.SurfaceCard, p.BorderSubtle, 0.5, false, true, func(gtx layout.Context) layout.Dimensions {
			return layout.Dimensions{Size: image.Pt(gtx.Constraints.Max.X, gtx.Dp(item.botPad))}
		})
	}

	turn := sess.Turns[item.turnIdx]
	toolKey := fmt.Sprintf("%s:%d", sess.GlobalID, turn.TurnIndex)

	return drawCardSlice(gtx, 14, p.SurfaceCard, p.BorderSubtle, 0.5, item.isTurnTop, item.isTurnBot, func(gtx layout.Context) layout.Dimensions {
		return layout.Inset{Left: unit.Dp(14), Right: unit.Dp(14), Top: item.topPad, Bottom: item.botPad}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
			switch item.kind {
			case detailItemTurnHeader:
				copyBtn := u.getBtn(s.turnCopyBtns, toolKey)
				if copyBtn.Clicked(gtx) {
					txt := fmt.Sprintf("User:\n%s\n\nAssistant:\n%s", turn.UserText, turn.AssistantText)
					u.copyText(gtx, app, txt, fmt.Sprintf("已复制第 %d 轮", turn.TurnIndex))
				}
				distillBtn := u.getBtn(s.turnDistillBtns, toolKey)
				if distillBtn.Clicked(gtx) {
					tc := turn
					u.openDistillSheet(sess, &tc)
				}
				handoffBtn := u.getBtn(s.turnHandoffBtns, toolKey)
				if handoffBtn.Clicked(gtx) {
					u.copyText(gtx, app, fmt.Sprintf("## 接力起点（%s 第 %d 轮）\n\n用户：%s\n\n助手：%s", sess.Title, turn.TurnIndex, turn.UserText, turn.AssistantText), fmt.Sprintf("已复制从第 %d 轮起的接力 Prompt", turn.TurnIndex))
				}
				var acts []layout.FlexChild
				acts = append(acts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawTinyIconBtn(gtx, p, copyBtn, iconCopy, p.TextTertiary)
				}))
				if vaultReady {
					acts = append(acts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawTinyIconBtn(gtx, p, distillBtn, iconSparkles, p.TextTertiary)
					}))
				}
				acts = append(acts, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
					return drawTinyIconBtn(gtx, p, handoffBtn, iconRelay, p.TextTertiary)
				}))
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineLabel(gtx, th, fmt.Sprintf("第 %d 轮", turn.TurnIndex), 11, font.SemiBold, p.TextSecondary)
					}),
					layout.Rigid(layout.Spacer{Width: 8}.Layout),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawSingleLineMono(gtx, th, formatShortTime(turn.TimestampMs), 10.5, font.Normal, p.TextTertiary)
					}),
					layout.Flexed(1, drawFlexSpacer),
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Alignment: layout.Middle}.Layout(gtx, acts...)
					}),
				)

			case detailItemUserText:
				// Align the 22dp circular avatar vertically with line 1 of 13sp text.
				topDp := roleAvatarTextTopDp(gtx, th, 13, 22)
				return layout.Flex{Alignment: layout.Start}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawRoleAvatar(gtx, p.FillSecondary, p.TextSecondary, iconUser)
					}),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: topDp}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, turn.UserText, 13, font.Medium, p.TextPrimary, 1.55, 0)
						})
					}),
				)

			case detailItemAssistantPlain:
				topDp := roleAvatarTextTopDp(gtx, th, 13, 22)
				return layout.Flex{Alignment: layout.Start}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						return drawRoleAvatar(gtx, p.ActionPrimary, p.OnActionPrimary, iconBot)
					}),
					layout.Rigid(layout.Spacer{Width: 10}.Layout),
					layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Top: topDp}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return drawBodyLabel(gtx, th, turn.AssistantText, 13, font.Normal, p.TextPrimary, 1.5, 0)
						})
					}),
				)

			case detailItemAssistantMDBlock:
				textTop := unit.Dp(0)
				if item.showBotAvatar && item.md.kind != mdHeading && item.md.kind != mdDivider && item.md.kind != mdTable {
					textTop = roleAvatarTextTopDp(gtx, th, 13, 22)
				}
				content := func(gtx layout.Context) layout.Dimensions {
					return layout.Inset{Top: textTop}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						return drawMarkdownSimpleBlock(gtx, th, p, item.md, p.TextPrimary)
					})
				}
				if item.showBotAvatar {
					return layout.Flex{Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawRoleAvatar(gtx, p.ActionPrimary, p.OnActionPrimary, iconBot)
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Flexed(1, content),
					)
				}
				return layout.Inset{Left: unit.Dp(32)}.Layout(gtx, content)

			case detailItemCodeHeader:
				cb := u.getBtn(s.codeCopyBtns, item.codeKey)
				if cb.Clicked(gtx) {
					u.copyText(gtx, app, item.md.text, "已复制代码块")
				}
				langLabel := item.md.lang
				if langLabel == "" {
					langLabel = "code"
				}
				codeHdr := func(gtx layout.Context) layout.Dimensions {
					return drawCardSlice(gtx, 8, p.FillSecondary, p.BorderSubtle, 0.5, true, false, func(gtx layout.Context) layout.Dimensions {
						return layout.Flex{Axis: layout.Vertical}.Layout(gtx,
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(6), Top: unit.Dp(4), Bottom: unit.Dp(4)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
									return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
										layout.Flexed(1, func(gtx layout.Context) layout.Dimensions {
											return drawSingleLineMono(gtx, th, langLabel, 10.5, font.SemiBold, p.TextTertiary)
										}),
										layout.Rigid(func(gtx layout.Context) layout.Dimensions {
											return drawIconPillButtonH(gtx, th, p, cb, iconCopy, "复制", roleQuiet, true, 22)
										}),
									)
								})
							}),
							layout.Rigid(func(gtx layout.Context) layout.Dimensions {
								return drawDivider(gtx, p)
							}),
						)
					})
				}
				if item.showBotAvatar {
					return layout.Flex{Alignment: layout.Start}.Layout(gtx,
						layout.Rigid(func(gtx layout.Context) layout.Dimensions {
							return drawRoleAvatar(gtx, p.ActionPrimary, p.OnActionPrimary, iconBot)
						}),
						layout.Rigid(layout.Spacer{Width: 10}.Layout),
						layout.Flexed(1, codeHdr),
					)
				}
				return layout.Inset{Left: unit.Dp(32)}.Layout(gtx, codeHdr)

			case detailItemCodeChunk:
				scrollKey := fmt.Sprintf("%s:c%d", item.codeKey, item.chunkIdx)
				hList := s.codeScrollLists[scrollKey]
				if hList == nil {
					hList = &widget.List{}
					hList.Axis = layout.Horizontal
					s.codeScrollLists[scrollKey] = hList
				}
				padTop := unit.Dp(0)
				if item.chunkIdx == 0 {
					padTop = unit.Dp(10)
				}
				padBot := unit.Dp(0)
				isLastChunk := item.chunkIdx == item.chunkTotal-1
				if isLastChunk {
					padBot = unit.Dp(10)
				}
				return layout.Inset{Left: unit.Dp(32)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawCardSlice(gtx, 8, p.SurfaceBase, p.BorderSubtle, 0.5, false, isLastChunk, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: padTop, Bottom: padBot}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							return hList.Layout(gtx, 1, func(gtx layout.Context, _ int) layout.Dimensions {
								return drawMarkdownCodeText(gtx, th, p, item.chunkText)
							})
						})
					})
				})

			case detailItemToolToggle:
				toolBtn := u.getBtn(s.toolExpandBtns, toolKey)
				if toolBtn.Clicked(gtx) {
					s.toolExpanded[toolKey] = !s.toolExpanded[toolKey]
					s.toolToggleGen++
					gtx.Execute(op.InvalidateCmd{})
				}
				chev := iconChevronRight
				if item.toolExpanded {
					chev = iconChevronDown
				}
				return layout.Inset{Left: unit.Dp(32)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return toolBtn.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
						bg := color.NRGBA{}
						if toolBtn.Hovered() {
							pointer.CursorPointer.Add(gtx.Ops)
							bg = p.FillSecondary
						}
						gtx.Constraints.Min = image.Point{}
						return drawSurfaceBoxStroke(gtx, bg, color.NRGBA{}, 0, 6, func(gtx layout.Context) layout.Dimensions {
							return layout.Inset{Left: unit.Dp(4), Right: unit.Dp(8), Top: unit.Dp(2), Bottom: unit.Dp(2)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
								return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
									layout.Rigid(func(gtx layout.Context) layout.Dimensions { return drawVecIcon(gtx, chev, 11, p.TextTertiary) }),
									layout.Rigid(layout.Spacer{Width: 4}.Layout),
									layout.Rigid(func(gtx layout.Context) layout.Dimensions {
										return drawSingleLineLabel(gtx, th, fmt.Sprintf("%d 个工具调用", item.toolCount), 11, font.Normal, p.TextTertiary)
									}),
								)
							})
						})
					})
				})

			case detailItemToolLine:
				padTop := unit.Dp(0)
				if item.isFirstToolLn {
					padTop = unit.Dp(7)
				}
				padBot := unit.Dp(0)
				if item.isLastToolLn {
					padBot = unit.Dp(7)
				}
				return layout.Inset{Left: unit.Dp(32)}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
					return drawCardSlice(gtx, 8, p.SurfaceBase, p.BorderSubtle, 0.5, item.isFirstToolLn, item.isLastToolLn, func(gtx layout.Context) layout.Dimensions {
						return layout.Inset{Left: unit.Dp(10), Right: unit.Dp(10), Top: padTop, Bottom: padBot}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
							gtx.Constraints.Min.Y = 0
							lbl := material.Label(th, 10.6, item.toolLine)
							lbl.Color = p.TextSecondary
							lbl.Font.Typeface = monoTypeface
							lbl.LineHeightScale = 1.42
							return lbl.Layout(gtx)
						})
					})
				})

			default:
				return layout.Dimensions{}
			}
		})
	})
}

var _ = runtime.GOOS
