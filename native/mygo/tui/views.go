// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package tui

import (
	"fmt"
	"strings"
	"time"

	"charm.land/lipgloss/v2"
	tea "charm.land/bubbletea/v2"

	"github.com/fpcMotif/obelisk/native/mygo/store"
)

// View renders the complete Obelisk TUI frame using Bubble Tea v2 tea.View.
func (m *Model) View() tea.View {
	base := m.renderBaseScreen()
	content := base

	if m.showHelp {
		content = m.composeModal(base, m.renderHelpModal())
	} else if m.showSubagentPicker {
		content = m.composeModal(base, m.renderSubagentPickerModal())
	}

	v := tea.NewView(content)
	v.AltScreen = true
	v.WindowTitle = m.windowTitle()
	v.MouseMode = tea.MouseModeCellMotion
	return v
}

func (m *Model) windowTitle() string {
	switch m.activeTab {
	case TabSessions:
		if m.activeSubagentID != "" {
			return "Obelisk — Subagent " + m.activeSubagentID
		}
		if m.sessionDetail.Session != nil && m.sessionDetail.Session.Title != "" {
			return "Obelisk — " + singleLine(m.sessionDetail.Session.Title)
		}
		return "Obelisk — Sessions"
	case TabMemories:
		return "Obelisk — Memories"
	case TabSettings:
		return "Obelisk — Settings"
	default:
		return "Obelisk"
	}
}

func (m *Model) renderBaseScreen() string {
	header := m.renderHeader()
	var body string
	switch m.activeTab {
	case TabSessions:
		body = m.renderSessionsWorkspace()
	case TabMemories:
		body = m.renderMemoriesWorkspace()
	case TabSettings:
		body = m.renderSettingsWorkspace()
	}
	footer := m.renderFooter()
	return lipgloss.JoinVertical(lipgloss.Left, header, body, footer)
}

func (m *Model) composeModal(base, modal string) string {
	modalW, modalH := lipgloss.Size(modal)
	x := max((m.width-modalW)/2, 0)
	y := max((m.height-modalH)/2, 0)

	bgLayer := lipgloss.NewLayer(base).X(0).Y(0).Z(0)
	fgLayer := lipgloss.NewLayer(modal).X(x).Y(y).Z(10)
	comp := lipgloss.NewCompositor(bgLayer, fgLayer)
	return comp.Render()
}

// -----------------------------------------------------------------------------
// Top Header Bar (2 lines: Brand + Tabs + WAL status, then active filter chips)
// -----------------------------------------------------------------------------

func (m *Model) renderHeader() string {
	t := m.theme

	brand := t.BrandMark.Render("◈ ") + t.BrandName.Render("OBELISK")

	tabs := []struct {
		key   string
		label string
		tab   Tab
	}{
		{"1", "Sessions", TabSessions},
		{"2", "Memories", TabMemories},
		{"3", "Settings", TabSettings},
	}
	tabParts := make([]string, 0, len(tabs))
	for _, tb := range tabs {
		text := fmt.Sprintf("[%s] %s", tb.key, tb.label)
		if m.activeTab == tb.tab {
			tabParts = append(tabParts, t.TabActive.Render(text))
		} else {
			tabParts = append(tabParts, t.TabInactive.Render(text))
		}
	}
	left := brand + "  " + strings.Join(tabParts, " ")

	var walBadge string
	switch {
	case m.store == nil:
		walBadge = t.WALMissing.Render("◌ NO DB")
	case m.walUpdates > 0:
		walBadge = t.WALOk.Render(fmt.Sprintf("● WAL +%d", m.walUpdates))
	default:
		walBadge = t.WALOk.Render("● WAL")
	}

	var counts string
	if m.store != nil {
		titled := max(m.stats.Sessions-m.stats.QuietSessions, 0)
		memCount := m.stats.MemoriesActive
		if m.includeQuiet && m.stats.QuietSessions > 0 {
			counts = t.HeaderMeta.Render(fmt.Sprintf("%d sessions · %d memories", m.stats.Sessions, memCount))
		} else {
			counts = t.HeaderMeta.Render(fmt.Sprintf("%d sessions · %d memories", titled, memCount))
		}
	} else {
		counts = t.HeaderMeta.Render("awaiting index")
	}

	right := counts + "  " + walBadge
	if lipgloss.Width(left)+lipgloss.Width(right)+2 > m.width {
		right = walBadge
	}
	gap := max(m.width-lipgloss.Width(left)-lipgloss.Width(right), 1)
	line1 := left + strings.Repeat(" ", gap) + right
	line1 = padRight(line1, m.width)

	line2 := m.renderFilterRibbon()
	return lipgloss.JoinVertical(lipgloss.Left, line1, line2)
}

func (m *Model) renderFilterRibbon() string {
	t := m.theme
	var chips []string

	switch m.activeTab {
	case TabSessions:
		src := m.currentSource()
		if src == "all" {
			chips = append(chips, t.Chip.Render("source: all"))
		} else {
			chips = append(chips, t.ChipActive.Render("source: "+src))
		}

		proj := m.currentProject()
		if proj == "all" {
			chips = append(chips, t.Chip.Render("project: all"))
		} else {
			chips = append(chips, t.ChipActive.Render("project: "+truncateWidth(proj, 24)))
		}

		if m.sortAscending {
			chips = append(chips, t.ChipActive.Render("sort: oldest ↑"))
		} else {
			chips = append(chips, t.Chip.Render("sort: newest ↓"))
		}

		if m.includeQuiet {
			chips = append(chips, t.ChipWarn.Render("quiet: shown"))
		}

		if m.sessionQuery != "" {
			chips = append(chips, t.ChipActive.Render(fmt.Sprintf("fts5: %q (%d)", truncateWidth(m.sessionQuery, 24), m.sessionsTotal)))
		}

		if m.activeSubagentID != "" {
			chips = append(chips, t.ChipSky.Render("↳ subagent: "+truncateWidth(m.activeSubagentID, 20)))
		}

	case TabMemories:
		switch m.memoryStatus {
		case store.MemoryStatusActive:
			chips = append(chips, t.ChipActive.Render("status: ● active"))
		case store.MemoryStatusArchived:
			chips = append(chips, t.ChipWarn.Render("status: ◌ archived"))
		default:
			chips = append(chips, t.Chip.Render("status: all"))
		}
		if m.memoryQuery != "" {
			chips = append(chips, t.ChipActive.Render(fmt.Sprintf("memories_fts: %q", truncateWidth(m.memoryQuery, 24))))
		}
		chips = append(chips, t.Chip.Render(fmt.Sprintf("shown: %d", len(m.memories))))
		chips = append(chips, t.Chip.Render("sync-ready metadata"))

	case TabSettings:
		chips = append(chips, t.Chip.Render("mode: read-only WAL"))
		if m.paths.Layout != "" {
			chips = append(chips, t.Chip.Render("layout: "+string(m.paths.Layout)))
		}
		if m.settingsStatus.MetadataNeverIndexPresent {
			chips = append(chips, t.ChipActive.Render("● .metadata_never_index"))
		} else {
			chips = append(chips, t.ChipWarn.Render("◌ Spotlight unguarded"))
		}
		if m.buildRunning {
			chips = append(chips, t.ChipSky.Render("◌ building index…"))
		}
	}

	ribbon := strings.Join(chips, " ")
	if lipgloss.Width(ribbon) > m.width {
		// Drop trailing chips cleanly if terminal is very narrow.
		fitted := make([]string, 0, len(chips))
		used := 0
		for _, ch := range chips {
			cw := lipgloss.Width(ch)
			sep := 0
			if len(fitted) > 0 {
				sep = 1
			}
			if used+sep+cw > m.width {
				break
			}
			fitted = append(fitted, ch)
			used += sep + cw
		}
		ribbon = strings.Join(fitted, " ")
	}
	return padRight(ribbon, m.width)
}

// -----------------------------------------------------------------------------
// Sessions Workspace (Master-Detail >= 104 cols, Single-Pane < 104 cols)
// -----------------------------------------------------------------------------

func (m *Model) renderSessionsWorkspace() string {
	if m.store == nil {
		return m.renderMissingDBWorkspace("Sessions")
	}

	bodyH := m.bodyHeight()
	if m.isWide() {
		leftPane := m.renderSessionListPane(m.listPaneWidth(), bodyH)
		rightPane := m.renderSessionDetailPane(m.detailPaneWidth(), bodyH)
		return lipgloss.JoinHorizontal(lipgloss.Top, leftPane, " ", rightPane)
	}

	if m.focus == PaneDetail && m.selectedSessionID != "" {
		return m.renderSessionDetailPane(m.width, bodyH)
	}
	return m.renderSessionListPane(m.width, bodyH)
}

func (m *Model) renderSessionListPane(width, height int) string {
	t := m.theme
	innerW := max(width-4, 16)
	innerH := max(height-2, 4)

	// Header row inside list pane
	titleStyle := t.PaneTitleDim
	if m.focus == PaneList {
		titleStyle = t.PaneTitle
	}
	leftLabel := titleStyle.Render("Sessions")
	var rightLabel string
	if len(m.sessions) > 0 {
		rightLabel = t.PaneCount.Render(fmt.Sprintf("%d/%d", m.sessionCursor+1, len(m.sessions)))
		if !m.isWide() {
			rightLabel = t.MetaText.Render("[Enter open] ") + rightLabel
		}
	} else {
		rightLabel = t.PaneCount.Render("0")
	}
	hdrGap := max(innerW-lipgloss.Width(leftLabel)-lipgloss.Width(rightLabel), 1)
	paneHdr := leftLabel + strings.Repeat(" ", hdrGap) + rightLabel

	// Search bar row
	searchRow := m.renderSearchRow(innerW, m.sessionQuery, "Search messages_fts…")
	rule := horizontalRule(t, innerW)

	listH := max(innerH-3, 1)
	listBody := m.renderSessionRows(innerW, listH)

	content := lipgloss.JoinVertical(lipgloss.Left, paneHdr, searchRow, rule, listBody)

	frame := t.PaneInactive
	if m.focus == PaneList {
		frame = t.PaneActive
	}
	return frame.Width(width).Height(height).Render(content)
}

func (m *Model) renderSearchRow(innerW int, activeQuery, placeholder string) string {
	t := m.theme
	if m.searchActive {
		return m.searchInput.View()
	}
	if activeQuery != "" {
		tag := "/ " + truncateWidth(activeQuery, max(innerW-14, 8))
		hint := t.MetaText.Render(" [Esc clear]")
		return t.SearchActiveBar.Render(tag) + hint
	}
	return t.SearchHint.Render(truncateWidth("/ "+placeholder, innerW))
}

func (m *Model) renderSessionRows(innerW, maxLines int) string {
	t := m.theme
	if len(m.sessions) == 0 {
		msg := "No matching sessions."
		if m.sessionQuery != "" {
			msg = fmt.Sprintf("No matches for %q — press Esc to clear.", m.sessionQuery)
		}
		return t.EmptyState.Render(truncateWidth(msg, innerW))
	}

	// Compute height per row (2 lines normally, 3 lines when FTS5 snippet is present).
	rowHeights := make([]int, len(m.sessions))
	for i, s := range m.sessions {
		if strings.TrimSpace(s.MatchSnippet) != "" {
			rowHeights[i] = 3
		} else {
			rowHeights[i] = 2
		}
	}

	// Determine visible slice keeping m.sessionCursor cleanly centered/in view.
	startIdx := 0
	if m.sessionCursor > 0 {
		startIdx = m.sessionCursor
		used := rowHeights[m.sessionCursor]
		for startIdx > 0 {
			nextH := rowHeights[startIdx-1] + 1
			if used+nextH > maxLines/2+rowHeights[m.sessionCursor] {
				break
			}
			startIdx--
			used += nextH
		}
	}

	var rendered []string
	usedLines := 0
	for i := startIdx; i < len(m.sessions); i++ {
		item := m.sessions[i]
		need := rowHeights[i]
		if len(rendered) > 0 {
			need++ // 1 blank breathing line between cards when room permits
		}
		if usedLines+need > maxLines {
			// If we haven't rendered anything yet, clip to fit at least the cursor row.
			if len(rendered) > 0 {
				break
			}
		}
		if len(rendered) > 0 && usedLines+1+rowHeights[i] <= maxLines {
			rendered = append(rendered, "")
			usedLines++
		}
		rowStr := m.renderSessionRow(item, i == m.sessionCursor, innerW)
		rendered = append(rendered, rowStr)
		usedLines += rowHeights[i]
	}

	return strings.Join(rendered, "\n")
}

func (m *Model) renderSessionRow(s store.SessionSummary, selected bool, innerW int) string {
	t := m.theme

	cursor := "  "
	if selected {
		cursor = t.RowCursor.Render("▎ ")
	}

	titleRaw := singleLine(s.Title)
	if titleRaw == "" {
		titleRaw = "(untitled session)"
	}

	ts := formatShortTimestamp(s.DisplayTimestamp())
	tsRendered := t.RowMeta.Render(ts)
	tsW := lipgloss.Width(tsRendered)

	titleMax := max(innerW-2-tsW-1, 8)
	titleText := truncateWidth(titleRaw, titleMax)
	var titleStyled string
	if selected {
		titleStyled = t.RowTitleSel.Render(titleText)
	} else {
		titleStyled = t.RowTitle.Render(titleText)
	}
	gap := max(innerW-2-lipgloss.Width(titleStyled)-tsW, 1)
	line1 := cursor + titleStyled + strings.Repeat(" ", gap) + tsRendered

	// Line 2: project · [source] · msgs · optional branch (display-only, zero provider branching)
	metaParts := make([]string, 0, 4)
	if s.Project != "" {
		metaParts = append(metaParts, truncateWidth(singleLine(s.Project), 18))
	}
	if s.Source != "" {
		metaParts = append(metaParts, "["+singleLine(s.Source)+"]")
	}
	metaParts = append(metaParts, fmt.Sprintf("%d msgs", s.MessageCount))
	if s.GitBranch != "" {
		metaParts = append(metaParts, "⎇ "+truncateWidth(singleLine(s.GitBranch), 16))
	}
	metaLine := truncateWidth(strings.Join(metaParts, " · "), max(innerW-2, 8))
	line2 := "  " + t.RowMeta.Render(metaLine)

	lines := []string{line1, line2}
	if strings.TrimSpace(s.MatchSnippet) != "" {
		snip := renderSnippet(t, s.MatchSnippet, max(innerW-4, 8))
		lines = append(lines, "  "+t.RowCursor.Render("↳ ")+snip)
	}

	if selected {
		out := make([]string, len(lines))
		for i, l := range lines {
			out[i] = t.RowSelected.Width(innerW).Render(l)
		}
		return strings.Join(out, "\n")
	}
	return strings.Join(lines, "\n")
}

func (m *Model) renderSessionDetailPane(width, height int) string {
	t := m.theme
	innerW := max(width-4, 20)

	// Sticky 3-line detail header
	headerBlock := m.renderSessionDetailHeader(innerW)

	scrollLabel := formatScrollIndicator(m.sessionVP.TotalLineCount(), m.sessionVP.VisibleLineCount(), m.sessionVP.ScrollPercent())
	ruleW := max(innerW-lipgloss.Width(scrollLabel)-1, 1)
	divider := horizontalRule(t, ruleW) + " " + t.MetaText.Render(scrollLabel)

	content := lipgloss.JoinVertical(lipgloss.Left, headerBlock, divider, m.sessionVP.View())

	frame := t.PaneInactive
	if m.focus == PaneDetail {
		frame = t.PaneActive
	}
	return frame.Width(width).Height(height).Render(content)
}

func (m *Model) renderSessionDetailHeader(innerW int) string {
	t := m.theme

	if m.sessionDetail.Session == nil {
		line1 := t.PaneTitleDim.Render("Session Detail")
		line2 := t.EmptyState.Render("Select a session to inspect its canonical timeline.")
		return lipgloss.JoinVertical(lipgloss.Left, line1, line2, "")
	}

	sess := m.sessionDetail.Session

	// Line 1: Subagent breadcrumb OR session title
	var line1 string
	if m.activeSubagentID != "" {
		parentTitle := truncateWidth(nonEmpty(singleLine(sess.Title), sess.ID), max(innerW/3, 14))
		crumb := fmt.Sprintf("Session %s ▸ Subagent %s", parentTitle, m.activeSubagentID)
		backHint := t.MetaText.Render(" [Esc back]")
		crumb = truncateWidth(crumb, max(innerW-lipgloss.Width(backHint)-2, 12))
		line1 = t.Breadcrumb.Render(crumb) + backHint
	} else {
		prefix := ""
		if !m.isWide() {
			prefix = t.MetaText.Render("← [Esc] ")
		}
		title := nonEmpty(singleLine(sess.Title), "(untitled session)")
		line1 = prefix + t.PaneTitle.Render(truncateWidth(title, max(innerW-lipgloss.Width(prefix), 10)))
	}

	// Line 2: Provenance metadata (project, branch, source, messages, time)
	metaItems := make([]string, 0, 5)
	if sess.Project != "" {
		metaItems = append(metaItems, singleLine(sess.Project))
	}
	if sess.GitBranch != "" {
		metaItems = append(metaItems, "⎇ "+singleLine(sess.GitBranch))
	}
	if sess.Source != "" {
		metaItems = append(metaItems, "["+singleLine(sess.Source)+"]")
	}
	metaItems = append(metaItems, fmt.Sprintf("%d visible", len(m.sessionDetail.Messages)))
	if sess.DisplayTimestamp() != "" {
		metaItems = append(metaItems, formatShortTimestamp(sess.DisplayTimestamp()))
	}
	line2 := t.MetaText.Render(truncateWidth(strings.Join(metaItems, " · "), innerW))

	// Line 3: Interactive disclosure & subagent pills
	pills := make([]string, 0, 3)
	if m.showThinking {
		pills = append(pills, t.ChipWarn.Render("[t] Thinking: expanded"))
	} else {
		pills = append(pills, t.Chip.Render("[t] Thinking: collapsed"))
	}

	if m.activeSubagentID != "" {
		if sub := m.findParentSubagent(m.activeSubagentID); sub != nil {
			info := fmt.Sprintf("↳ %s", nonEmpty(sub.AgentType, "subagent"))
			if sub.Description != "" {
				info += ": " + truncateWidth(singleLine(sub.Description), 28)
			}
			if sub.DurationMs != nil {
				info += " · " + formatDurationMs(*sub.DurationMs)
			}
			if sub.TotalTokens != nil {
				info += " · " + formatCount(*sub.TotalTokens) + " tok"
			}
			pills = append(pills, t.ChipSky.Render(info))
		}
	} else if len(m.parentSubagents) > 0 {
		pills = append(pills, t.ChipSky.Render(fmt.Sprintf("[a] Subagents (%d)", len(m.parentSubagents))))
	}

	if len(m.sessionDetail.Workflows) > 0 {
		pills = append(pills, t.ChipWarn.Render(fmt.Sprintf("❖ Workflows (%d)", len(m.sessionDetail.Workflows))))
	}

	line3 := strings.Join(pills, " ")
	if lipgloss.Width(line3) > innerW {
		line3 = pills[0]
	}

	return lipgloss.JoinVertical(lipgloss.Left, line1, line2, line3)
}

func (m *Model) findParentSubagent(agentID string) *store.SubagentRef {
	for i := range m.parentSubagents {
		if m.parentSubagents[i].AgentID == agentID {
			return &m.parentSubagents[i]
		}
	}
	return nil
}

// renderActiveDetailViewport rebuilds the ADR-0007 session/subagent timeline inside sessionVP.
func (m *Model) renderActiveDetailViewport(preserveScroll bool) {
	prevOffset := m.sessionVP.YOffset()
	width := max(m.sessionVP.Width(), 24)
	rendered := m.renderSessionTimeline(width)
	m.sessionVP.SetContent(rendered)
	if preserveScroll {
		m.sessionVP.SetYOffset(prevOffset)
	} else {
		m.sessionVP.GotoTop()
	}
}

// renderSessionTimeline renders a SessionDetailSnapshot strictly via ADR-0007 canonical fields.
// Zero provider/source branching occurs anywhere in this renderer.
func (m *Model) renderSessionTimeline(width int) string {
	t := m.theme
	if m.sessionDetailErr != nil {
		return t.ErrBadge.Render("✕ ERROR") + "\n" + t.MetaText.Render(m.sessionDetailErr.Error())
	}
	if m.sessionDetail.Session == nil {
		return t.EmptyState.Render("No session selected.")
	}
	if len(m.sessionDetail.Messages) == 0 && len(m.sessionDetail.Summaries) == 0 {
		return t.EmptyState.Render("No visible messages in this timeline.")
	}

	blocks := make([]string, 0, len(m.sessionDetail.Messages)+len(m.sessionDetail.Summaries))
	for _, msg := range m.sessionDetail.Messages {
		blocks = append(blocks, m.renderTimelineMessage(msg, width))
	}

	if len(m.sessionDetail.Summaries) > 0 {
		blocks = append(blocks, m.renderSummariesSection(m.sessionDetail.Summaries, width))
	}

	return strings.Join(blocks, "\n\n")
}

func (m *Model) renderTimelineMessage(msg store.AssembledMessage, width int) string {
	t := m.theme
	cardInnerW := max(width-3, 16)

	// Canonical role classification (strictly from Role/Type/IsMeta/HarnessKind, never provider).
	role := strings.ToLower(strings.TrimSpace(msg.Role))
	if role == "" {
		role = strings.ToLower(strings.TrimSpace(msg.Type))
	}

	var badge string
	accentColor := ColorBorderSoft
	var cardBg = ColorAsstBg

	switch {
	case msg.IsMeta || role == "system":
		label := "SYSTEM"
		if msg.HarnessKind != "" {
			label = "HARNESS · " + strings.ToUpper(sanitizeUntrusted(msg.HarnessKind))
		} else if msg.IsMeta {
			label = "META"
		}
		badge = t.SystemBadge.Render("◈ " + label)
		accentColor = ColorIndigo
		cardBg = ColorBg2
	case role == "user":
		badge = t.UserBadge.Render("▸ USER")
		accentColor = ColorAccent
		cardBg = ColorUserBg
	default:
		badge = t.AsstBadge.Render("◆ ASSISTANT")
		accentColor = ColorBorderSoft
		cardBg = ColorAsstBg
	}

	// Metadata suffix beside badge
	metaParts := make([]string, 0, 5)
	if ts := formatTimeOnly(msg.Timestamp); ts != "" {
		metaParts = append(metaParts, ts)
	}
	if msg.Model != "" {
		metaParts = append(metaParts, sanitizeUntrusted(msg.Model))
	}
	if msg.TurnDurationMs != nil && *msg.TurnDurationMs > 0 {
		metaParts = append(metaParts, formatDurationMs(*msg.TurnDurationMs))
	}
	if msg.InputTokens != nil || msg.OutputTokens != nil {
		var inTok, outTok int64
		if msg.InputTokens != nil {
			inTok = *msg.InputTokens
		}
		if msg.OutputTokens != nil {
			outTok = *msg.OutputTokens
		}
		metaParts = append(metaParts, fmt.Sprintf("%s→%s tok", formatCount(inTok), formatCount(outTok)))
	}

	hdrLine := badge
	if len(metaParts) > 0 {
		hdrLine += " " + t.MetaText.Render(truncateWidth(strings.Join(metaParts, " · "), max(cardInnerW-lipgloss.Width(badge)-1, 8)))
	}

	sections := []string{hdrLine}

	// Thinking disclosure block (toggled with 't')
	if strings.TrimSpace(msg.Thinking) != "" {
		sections = append(sections, m.renderThinkingBlock(msg.Thinking, cardInnerW))
	}

	// Message prose body
	if strings.TrimSpace(msg.Text) != "" {
		sections = append(sections, renderMarkdownBody(t, msg.Text, cardInnerW))
	}

	// Attached skill instructions (canonical content_type == "skill_instructions")
	if strings.TrimSpace(msg.SkillMarkdown) != "" {
		skillLabel := "✦ SKILL INSTRUCTIONS"
		if msg.Skill != "" {
			skillLabel += " · " + sanitizeUntrusted(msg.Skill)
		}
		skillBody := renderMarkdownBody(t, msg.SkillMarkdown, max(cardInnerW-3, 12))
		sections = append(sections, t.SkillHeader.Render(skillLabel)+"\n"+t.SkillCard.Render(skillBody))
	}

	// Tool call cards formatted via store.FormatToolCall
	for _, tc := range msg.ToolCalls {
		sections = append(sections, m.renderToolCallCard(tc, cardInnerW))
	}

	body := strings.Join(sections, "\n")
	return t.messageRail(accentColor, cardBg, width).Render(body)
}

func (m *Model) renderThinkingBlock(thinking string, width int) string {
	t := m.theme
	clean := strings.TrimSpace(sanitizeUntrusted(thinking))
	if !m.showThinking {
		lineCount := strings.Count(clean, "\n") + 1
		summary := fmt.Sprintf("◇ THINKING · collapsed (%d chars, %d lines) — [t] expand", len([]rune(clean)), lineCount)
		return t.ThinkingHeader.Render(truncateWidth(summary, width))
	}

	hdr := t.ThinkingHeader.Render("◈ THINKING · expanded — [t] collapse")
	wrappedLines := make([]string, 0)
	for _, rawLine := range strings.Split(clean, "\n") {
		for _, wl := range wrapPlainText(rawLine, max(width-2, 10)) {
			wrappedLines = append(wrappedLines, t.ThinkingBar.Render("┆ ")+t.ThinkingText.Render(wl))
		}
	}
	return hdr + "\n" + strings.Join(wrappedLines, "\n")
}

func (m *Model) renderToolCallCard(tc store.AssembledToolCall, width int) string {
	t := m.theme
	pres := store.FormatToolCall(tc)
	innerW := max(width-4, 16)

	var sections []string

	switch pres.Kind {
	case store.ToolKindEdit:
		fileLabel := nonEmpty(sanitizeUntrusted(pres.FilePath), sanitizeUntrusted(pres.ArgPreview))
		stats := fmt.Sprintf(" %s %s",
			t.DiffStatAdd.Render(fmt.Sprintf("+%d", pres.AddedLines)),
			t.DiffStatDel.Render(fmt.Sprintf("-%d", pres.RemovedLines)),
		)
		hdr := t.ToolHeader.Render("✎ "+sanitizeUntrusted(pres.ToolName)) + " " +
			t.ToolArg.Render(truncateWidth(fileLabel, max(innerW-lipgloss.Width(pres.ToolName)-14, 8))) +
			stats
		sections = append(sections, hdr)
		sections = append(sections, m.renderDiffLines(pres.Diff, innerW))
		if pres.IsError && pres.FormattedOutput != "" {
			sections = append(sections, t.ToolErrBadge.Render("✕ ERROR")+"\n"+m.renderCompactPayload(pres.FormattedOutput, innerW, 8))
		}

	case store.ToolKindTerminal:
		statusBadge := t.ToolOkBadge.Render("✓ OK")
		if pres.IsError {
			statusBadge = t.ToolErrBadge.Render("✕ ERROR")
		} else if tc.Result == nil {
			statusBadge = t.MetaText.Render("◌ pending")
		}
		title := t.ToolHeader.Render("❯ " + sanitizeUntrusted(pres.ToolName))
		if pres.Description != "" {
			title += " " + t.MetaText.Render(truncateWidth(singleLine(pres.Description), max(innerW-24, 8)))
		}
		gap := max(innerW-lipgloss.Width(title)-lipgloss.Width(statusBadge), 1)
		sections = append(sections, title+strings.Repeat(" ", gap)+statusBadge)

		cmdClean := sanitizeUntrusted(pres.Command)
		for i, cl := range wrapPlainText(cmdClean, max(innerW-2, 10)) {
			if i == 0 {
				sections = append(sections, t.TermPrompt.Render("$ ")+t.TermCommand.Render(cl))
			} else {
				sections = append(sections, "  "+t.TermCommand.Render(cl))
			}
		}
		if strings.TrimSpace(pres.FormattedOutput) != "" {
			sections = append(sections, horizontalRule(t, innerW))
			sections = append(sections, m.renderCompactPayload(pres.FormattedOutput, innerW, 14))
		}

	case store.ToolKindSkill:
		hdr := t.SkillHeader.Render("✦ "+sanitizeUntrusted(pres.ToolName)) + " " +
			t.ToolArg.Render(truncateWidth(singleLine(pres.ArgPreview), max(innerW-14, 8)))
		sections = append(sections, hdr)
		if strings.TrimSpace(pres.FormattedOutput) != "" {
			sections = append(sections, m.renderCompactPayload(pres.FormattedOutput, innerW, 6))
		}

	default:
		hdr := t.ToolHeader.Render("⚙ " + sanitizeUntrusted(pres.ToolName))
		if pres.ArgPreview != "" {
			hdr += " " + t.ToolArg.Render(truncateWidth(singleLine(pres.ArgPreview), max(innerW-lipgloss.Width(pres.ToolName)-12, 8)))
		}
		if pres.IsError {
			hdr += " " + t.ToolErrBadge.Render("✕ ERROR")
		}
		sections = append(sections, hdr)
		if strings.TrimSpace(pres.FormattedOutput) != "" {
			sections = append(sections, m.renderCompactPayload(pres.FormattedOutput, innerW, 10))
		} else if strings.TrimSpace(pres.FormattedInput) != "" && pres.FormattedInput != "{}" {
			sections = append(sections, m.renderCompactPayload(pres.FormattedInput, innerW, 6))
		}
	}

	if pres.Truncated {
		sections = append(sections, t.MetaText.Render("… payload truncated for display safety"))
	}

	box := t.ToolBox
	if pres.IsError {
		box = t.ToolErrBox
	}
	card := box.Width(width).Render(strings.Join(sections, "\n"))

	// Attached subagent drilldown callout
	if tc.Subagent != nil {
		card += "\n" + m.renderAttachedSubagent(*tc.Subagent, width)
	}

	// Attached workflow execution card
	if tc.Workflow != nil {
		card += "\n" + m.renderAttachedWorkflow(*tc.Workflow, width)
	}

	return card
}

func (m *Model) renderDiffLines(lines []store.DiffLine, innerW int) string {
	t := m.theme
	if len(lines) == 0 {
		return t.EmptyState.Render("(no diff lines)")
	}
	const maxDisplayDiffLines = 60
	limit := min(len(lines), maxDisplayDiffLines)
	rendered := make([]string, 0, limit+1)
	codeW := max(innerW-12, 12)

	for i := 0; i < limit; i++ {
		dl := lines[i]
		oldNum := "   "
		if dl.OldLine > 0 {
			oldNum = fmt.Sprintf("%3d", dl.OldLine)
		}
		newNum := "   "
		if dl.NewLine > 0 {
			newNum = fmt.Sprintf("%3d", dl.NewLine)
		}
		gutter := t.DiffGutter.Render(oldNum + " " + newNum + " ")
		text := truncateWidth(sanitizeUntrusted(dl.Text), codeW)

		switch dl.Kind {
		case store.DiffAdded:
			rendered = append(rendered, gutter+t.DiffAdd.Render("+ "+text))
		case store.DiffRemoved:
			rendered = append(rendered, gutter+t.DiffDel.Render("- "+text))
		default:
			rendered = append(rendered, gutter+t.DiffCtx.Render("  "+text))
		}
	}
	if len(lines) > maxDisplayDiffLines {
		rendered = append(rendered, t.MetaText.Render(fmt.Sprintf("… %d more diff lines", len(lines)-maxDisplayDiffLines)))
	}
	return strings.Join(rendered, "\n")
}

func (m *Model) renderCompactPayload(raw string, innerW, maxLines int) string {
	t := m.theme
	clean := strings.TrimRight(sanitizeUntrusted(raw), "\n")
	if clean == "" {
		return ""
	}
	rawLines := strings.Split(clean, "\n")
	out := make([]string, 0, min(len(rawLines), maxLines)+1)
	for _, rl := range rawLines {
		for _, wl := range wrapPlainText(rl, max(innerW, 10)) {
			if len(out) >= maxLines {
				out = append(out, t.MetaText.Render(fmt.Sprintf("… (%d total lines)", len(rawLines))))
				return strings.Join(out, "\n")
			}
			out = append(out, t.TermOutput.Render(wl))
		}
	}
	return strings.Join(out, "\n")
}

func (m *Model) renderAttachedSubagent(sub store.SubagentRef, width int) string {
	t := m.theme
	innerW := max(width-4, 16)
	title := t.SubagentTitle.Render(fmt.Sprintf("↳ SUBAGENT %s", sanitizeUntrusted(sub.AgentID)))
	if sub.AgentType != "" {
		title += " " + t.RowBadge.Render(sanitizeUntrusted(sub.AgentType))
	}
	hint := t.MetaText.Render("[a] inspect")
	gap := max(innerW-lipgloss.Width(title)-lipgloss.Width(hint), 1)
	line1 := title + strings.Repeat(" ", gap) + hint

	meta := make([]string, 0, 4)
	if sub.Description != "" {
		meta = append(meta, singleLine(sub.Description))
	}
	if sub.MessageCount > 0 {
		meta = append(meta, fmt.Sprintf("%d msgs", sub.MessageCount))
	}
	if sub.DurationMs != nil {
		meta = append(meta, formatDurationMs(*sub.DurationMs))
	}
	if sub.TotalTokens != nil {
		meta = append(meta, formatCount(*sub.TotalTokens)+" tok")
	}
	body := line1
	if len(meta) > 0 {
		body += "\n" + t.MetaText.Render(truncateWidth(strings.Join(meta, " · "), innerW))
	}
	return t.SubagentCard.Width(width).Render(body)
}

func (m *Model) renderAttachedWorkflow(wf store.WorkflowDetail, width int) string {
	t := m.theme
	innerW := max(width-4, 16)
	name := nonEmpty(sanitizeUntrusted(wf.WorkflowName), sanitizeUntrusted(wf.RunID))
	status := nonEmpty(sanitizeUntrusted(wf.Status), "recorded")

	hdr := t.WorkflowTitle.Render("❖ WORKFLOW "+name) + " " + t.WarnBadge.Render(strings.ToUpper(status))
	statsParts := make([]string, 0, 3)
	agentCount := wf.AgentCount
	if agentCount == 0 {
		agentCount = len(wf.Agents)
	}
	statsParts = append(statsParts, fmt.Sprintf("%d agents", agentCount))
	if wf.DurationMs != nil {
		statsParts = append(statsParts, formatDurationMs(*wf.DurationMs))
	}
	if wf.TotalTokens != nil {
		statsParts = append(statsParts, formatCount(*wf.TotalTokens)+" tok")
	}
	lines := []string{
		hdr,
		t.MetaText.Render(strings.Join(statsParts, " · ")),
	}
	for _, ag := range wf.Agents {
		glyph := "●"
		if strings.EqualFold(ag.State, "done") || strings.EqualFold(ag.State, "completed") {
			glyph = "✓"
		}
		label := nonEmpty(sanitizeUntrusted(ag.Label), sanitizeUntrusted(ag.AgentID))
		row := fmt.Sprintf("  %s %s", glyph, label)
		if ag.Phase != "" {
			row += " · " + sanitizeUntrusted(ag.Phase)
		}
		if ag.AgentType != "" {
			row += " (" + sanitizeUntrusted(ag.AgentType) + ")"
		}
		if ag.State != "" {
			row += " [" + sanitizeUntrusted(ag.State) + "]"
		}
		if ag.ToolCalls != nil {
			row += fmt.Sprintf(" · %d tools", *ag.ToolCalls)
		}
		if ag.DurationMs != nil {
			row += " · " + formatDurationMs(*ag.DurationMs)
		}
		lines = append(lines, t.FieldValue.Render(truncateWidth(row, innerW)))
	}
	return t.WorkflowCard.Width(width).Render(strings.Join(lines, "\n"))
}

func (m *Model) renderSummariesSection(summaries []store.SummaryItem, width int) string {
	t := m.theme
	innerW := max(width-4, 16)
	blocks := make([]string, 0, len(summaries)+1)
	blocks = append(blocks, t.SummaryHeader.Render(fmt.Sprintf("≡ SESSION SUMMARIES (%d)", len(summaries))))
	for _, s := range summaries {
		meta := formatShortTimestamp(s.Timestamp)
		if s.InputTokens != nil || s.OutputTokens != nil {
			var inT, outT int64
			if s.InputTokens != nil {
				inT = *s.InputTokens
			}
			if s.OutputTokens != nil {
				outT = *s.OutputTokens
			}
			meta += fmt.Sprintf(" · %s→%s tok", formatCount(inT), formatCount(outT))
		}
		body := t.MetaText.Render(meta) + "\n" + renderMarkdownBody(t, s.Content, innerW)
		blocks = append(blocks, t.SummaryCard.Width(width).Render(body))
	}
	return strings.Join(blocks, "\n")
}

// -----------------------------------------------------------------------------
// Memories Workspace (Active / Archived / All + Sync-Ready Metadata + Jump)
// -----------------------------------------------------------------------------

func (m *Model) renderMemoriesWorkspace() string {
	if m.store == nil {
		return m.renderMissingDBWorkspace("Memories")
	}

	bodyH := m.bodyHeight()
	if m.isWide() {
		leftPane := m.renderMemoryListPane(m.listPaneWidth(), bodyH)
		rightPane := m.renderMemoryDetailPane(m.detailPaneWidth(), bodyH)
		return lipgloss.JoinHorizontal(lipgloss.Top, leftPane, " ", rightPane)
	}

	if m.focus == PaneDetail && m.selectedMemory != nil {
		return m.renderMemoryDetailPane(m.width, bodyH)
	}
	return m.renderMemoryListPane(m.width, bodyH)
}

func (m *Model) renderMemoryListPane(width, height int) string {
	t := m.theme
	innerW := max(width-4, 16)
	innerH := max(height-2, 4)

	titleStyle := t.PaneTitleDim
	if m.focus == PaneList {
		titleStyle = t.PaneTitle
	}
	leftLabel := titleStyle.Render("Memories")
	var rightLabel string
	if len(m.memories) > 0 {
		rightLabel = t.PaneCount.Render(fmt.Sprintf("%d/%d", m.memoryCursor+1, len(m.memories)))
	} else {
		rightLabel = t.PaneCount.Render("0")
	}
	hdrGap := max(innerW-lipgloss.Width(leftLabel)-lipgloss.Width(rightLabel), 1)
	paneHdr := leftLabel + strings.Repeat(" ", hdrGap) + rightLabel

	searchRow := m.renderSearchRow(innerW, m.memoryQuery, "Search memories_fts…")
	rule := horizontalRule(t, innerW)

	listH := max(innerH-3, 1)
	listBody := m.renderMemoryRows(innerW, listH)

	content := lipgloss.JoinVertical(lipgloss.Left, paneHdr, searchRow, rule, listBody)
	frame := t.PaneInactive
	if m.focus == PaneList {
		frame = t.PaneActive
	}
	return frame.Width(width).Height(height).Render(content)
}

func (m *Model) renderMemoryRows(innerW, maxLines int) string {
	t := m.theme
	if m.memoryErr != nil {
		return t.ErrBadge.Render("✕ ERROR") + "\n" + t.MetaText.Render(truncateWidth(m.memoryErr.Error(), innerW))
	}
	if len(m.memories) == 0 {
		msg := fmt.Sprintf("No %s memories found. Press [m] to cycle filter.", m.memoryStatus)
		return t.EmptyState.Render(truncateWidth(msg, innerW))
	}

	rowH := 2
	startIdx := 0
	if m.memoryCursor > 0 {
		perPage := max(maxLines/(rowH+1), 1)
		if m.memoryCursor >= perPage {
			startIdx = m.memoryCursor - perPage/2
		}
	}

	var rendered []string
	usedLines := 0
	for i := startIdx; i < len(m.memories); i++ {
		if len(rendered) > 0 && usedLines+1+rowH > maxLines {
			break
		}
		if len(rendered) > 0 {
			rendered = append(rendered, "")
			usedLines++
		}
		rendered = append(rendered, m.renderMemoryRow(m.memories[i], i == m.memoryCursor, innerW))
		usedLines += rowH
	}
	return strings.Join(rendered, "\n")
}

func (m *Model) renderMemoryRow(mem store.MemoryRecord, selected bool, innerW int) string {
	t := m.theme

	cursor := "  "
	if selected {
		cursor = t.RowCursor.Render("▎ ")
	}
	glyph := t.StatusActive.Render("● ")
	if mem.DeletedAt != "" {
		glyph = t.StatusArchived.Render("◌ ")
	}

	ts := formatShortTimestamp(nonEmpty(mem.UpdatedAt, mem.CreatedAt))
	tsRendered := t.RowMeta.Render(ts)
	tsW := lipgloss.Width(tsRendered)

	name := shortMemoryTitle(mem.Path, mem.Summary, mem.ID)
	nameMax := max(innerW-4-tsW-1, 8)
	nameTrunc := truncateWidth(name, nameMax)
	var nameStyled string
	if selected {
		nameStyled = t.RowTitleSel.Render(nameTrunc)
	} else {
		nameStyled = t.RowTitle.Render(nameTrunc)
	}
	gap := max(innerW-4-lipgloss.Width(nameStyled)-tsW, 1)
	line1 := cursor + glyph + nameStyled + strings.Repeat(" ", gap) + tsRendered

	statusLabel := "Active"
	if mem.DeletedAt != "" {
		statusLabel = "Archived"
	}
	metaParts := []string{statusLabel}
	if mem.Project != "" {
		metaParts = append(metaParts, singleLine(mem.Project))
	}
	if mem.BodySource != "" {
		metaParts = append(metaParts, "src:"+string(mem.BodySource))
	}
	line2 := "  " + t.RowMeta.Render(truncateWidth(strings.Join(metaParts, " · "), max(innerW-2, 8)))

	if selected {
		return t.RowSelected.Width(innerW).Render(line1) + "\n" + t.RowSelected.Width(innerW).Render(line2)
	}
	return line1 + "\n" + line2
}

func (m *Model) renderMemoryDetailPane(width, height int) string {
	t := m.theme
	innerW := max(width-4, 20)

	headerBlock := m.renderMemoryDetailHeader(innerW)

	scrollLabel := formatScrollIndicator(m.memoryVP.TotalLineCount(), m.memoryVP.VisibleLineCount(), m.memoryVP.ScrollPercent())
	ruleW := max(innerW-lipgloss.Width(scrollLabel)-1, 1)
	divider := horizontalRule(t, ruleW) + " " + t.MetaText.Render(scrollLabel)

	content := lipgloss.JoinVertical(lipgloss.Left, headerBlock, divider, m.memoryVP.View())

	frame := t.PaneInactive
	if m.focus == PaneDetail {
		frame = t.PaneActive
	}
	return frame.Width(width).Height(height).Render(content)
}

func (m *Model) renderMemoryDetailHeader(innerW int) string {
	t := m.theme
	if m.selectedMemory == nil {
		return lipgloss.JoinVertical(lipgloss.Left,
			t.PaneTitleDim.Render("Memory Detail"),
			t.EmptyState.Render("Select a memory record to inspect sync-ready metadata and provenance."),
			"",
		)
	}

	mem := m.selectedMemory
	var statusPill string
	if mem.DeletedAt != "" {
		statusPill = t.WarnBadge.Render("◌ ARCHIVED")
	} else {
		statusPill = t.OKBadge.Render("● ACTIVE")
	}
	title := shortMemoryTitle(mem.Path, mem.Summary, mem.ID)
	line1 := statusPill + " " + t.PaneTitle.Render(truncateWidth(title, max(innerW-lipgloss.Width(statusPill)-1, 10)))

	meta := fmt.Sprintf("id: %s · project: %s · updated: %s",
		mem.ID, nonEmpty(mem.Project, "—"), formatShortTimestamp(nonEmpty(mem.UpdatedAt, mem.CreatedAt)))
	line2 := t.MetaText.Render(truncateWidth(meta, innerW))

	var line3 string
	if mem.SessionID != "" {
		sessLabel := nonEmpty(singleLine(mem.SessionTitle), mem.SessionID)
		line3 = t.ChipSky.Render("[g] Jump to source session: " + truncateWidth(sessLabel, max(innerW-32, 10)))
	} else {
		line3 = t.Chip.Render("No linked source session")
	}
	return lipgloss.JoinVertical(lipgloss.Left, line1, line2, line3)
}

func (m *Model) renderMemoryDetailViewport(preserveScroll bool) {
	prevOffset := m.memoryVP.YOffset()
	width := max(m.memoryVP.Width(), 24)
	rendered := m.renderMemoryDetailContent(width)
	m.memoryVP.SetContent(rendered)
	if preserveScroll {
		m.memoryVP.SetYOffset(prevOffset)
	} else {
		m.memoryVP.GotoTop()
	}
}

func (m *Model) renderMemoryDetailContent(width int) string {
	t := m.theme
	if m.selectedMemory == nil {
		return t.EmptyState.Render("No memory selected.")
	}
	mem := m.selectedMemory
	cardInner := max(width-4, 20)

	// Sync-ready metadata card (explicitly exposes every sync contract field).
	rows := []string{
		t.ModalSection.Render("SYNC-READY METADATA & PROVENANCE"),
		m.kvRow("ID", mem.ID, cardInner),
		m.kvRow("Updated At", formatFullTimestamp(mem.UpdatedAt), cardInner),
		m.kvRow("Created At", formatFullTimestamp(mem.CreatedAt), cardInner),
	}
	if mem.DeletedAt != "" {
		deletedText := formatFullTimestamp(mem.DeletedAt)
		if mem.DeletedReason != "" {
			deletedText += " (" + singleLine(mem.DeletedReason) + ")"
		}
		rows = append(rows, m.kvRow("Deleted At", deletedText, cardInner))
	} else {
		rows = append(rows, m.kvRow("Deleted At", "— (active)", cardInner))
	}
	rows = append(rows,
		m.kvRow("Content Hash", nonEmpty(mem.ContentHash, "—"), cardInner),
		m.kvRow("Body Source", nonEmpty(string(mem.BodySource), "—"), cardInner),
		m.kvRow("Local Path", nonEmpty(mem.Path, "—"), cardInner),
	)
	if mem.SessionID != "" {
		prov := mem.SessionID
		if mem.SessionTitle != "" {
			prov = fmt.Sprintf("%s (%s)", singleLine(mem.SessionTitle), mem.SessionID)
		}
		if mem.MessageStart != "" || mem.MessageEnd != "" {
			prov += fmt.Sprintf(" [%s..%s]", mem.MessageStart, mem.MessageEnd)
		}
		rows = append(rows, m.kvRow("Source Session", prov, cardInner))
	}
	if strings.TrimSpace(mem.Anchors) != "" {
		rows = append(rows, m.kvRow("Anchors", singleLine(mem.Anchors), cardInner))
	}

	metaCard := t.Card.Width(width).Render(strings.Join(rows, "\n"))

	sections := []string{metaCard}
	if strings.TrimSpace(mem.Summary) != "" {
		sumLines := t.ModalSection.Render("SUMMARY") + "\n" + renderMarkdownBody(t, mem.Summary, cardInner)
		sections = append(sections, t.Card.Width(width).Render(sumLines))
	}

	bodyText := mem.Body
	if strings.TrimSpace(bodyText) == "" {
		bodyText = "(empty body)"
	}
	bodySection := t.ModalSection.Render("MEMORY BODY") + "\n\n" + renderMarkdownBody(t, bodyText, width)
	sections = append(sections, bodySection)

	return strings.Join(sections, "\n\n")
}

// -----------------------------------------------------------------------------
// Settings & Onboarding Workspace
// -----------------------------------------------------------------------------

func (m *Model) renderSettingsWorkspace() string {
	t := m.theme
	bodyH := m.bodyHeight()
	innerW := m.settingsInnerWidth()

	hdrLeft := t.PaneTitle.Render("Settings & Store Diagnostics")
	scrollLabel := formatScrollIndicator(m.settingsVP.TotalLineCount(), m.settingsVP.VisibleLineCount(), m.settingsVP.ScrollPercent())
	gap := max(innerW-lipgloss.Width(hdrLeft)-lipgloss.Width(scrollLabel), 1)
	hdr := hdrLeft + strings.Repeat(" ", gap) + t.MetaText.Render(scrollLabel)
	divider := horizontalRule(t, innerW)

	content := lipgloss.JoinVertical(lipgloss.Left, hdr, divider, m.settingsVP.View())
	return t.PaneActive.Width(m.width).Height(bodyH).Render(content)
}

func (m *Model) renderSettingsViewport(preserveScroll bool) {
	prevOffset := m.settingsVP.YOffset()
	width := max(m.settingsVP.Width(), 28)
	rendered := m.renderSettingsContent(width)
	m.settingsVP.SetContent(rendered)
	if preserveScroll {
		m.settingsVP.SetYOffset(prevOffset)
	} else {
		m.settingsVP.GotoTop()
	}
}

func (m *Model) renderSettingsContent(width int) string {
	t := m.theme
	st := m.settingsStatus
	sections := make([]string, 0, 5)

	// Calm missing-DB onboarding banner when store is nil.
	if m.store == nil {
		bannerW := max(width-4, 24)
		lines := []string{
			t.WarnBadge.Render("◌ INDEX NOT FOUND YET") + " " + t.PaneTitle.Render("Ready to build your local Obelisk index"),
			"",
			t.BodyText.Render(truncateWidth("No SQLite index was found at "+nonEmpty(m.paths.DBPath, "(unresolved path)"), bannerW)),
			t.MetaText.Render("Obelisk TUI opens the index strictly read-only and never writes or creates the database itself."),
			t.BodyText.Render("Press [b] right here to run `obelisk --build`, or run `obelisk --build` in your shell."),
		}
		if m.opts.MissingDBErr != nil {
			lines = append(lines, t.MetaText.Render("Detail: "+truncateWidth(m.opts.MissingDBErr.Error(), max(bannerW-8, 12))))
		}
		sections = append(sections, t.CardWarn.Width(width).Render(strings.Join(lines, "\n")))
	}

	// Build two structured diagnostic cards (side-by-side on wide screens, stacked on narrow).
	storageCardWidth := width
	runtimeCardWidth := width
	sideBySide := width >= 96
	if sideBySide {
		storageCardWidth = (width - 1) / 2
		runtimeCardWidth = width - storageCardWidth - 1
	}

	storageInner := max(storageCardWidth-4, 20)
	dbStatusText := "Missing"
	if st.DBExists {
		dbStatusText = fmt.Sprintf("Present (%s)", formatBytes(st.DBSizeBytes))
	}
	walStatusText := "None (checkpointed)"
	if st.WALExists {
		walStatusText = fmt.Sprintf("Active (%s)", formatBytes(st.WALSizeBytes))
	}
	storageLines := []string{
		t.ModalSection.Render("STORAGE & PATHS"),
		m.kvRow("DB Path", nonEmpty(st.Paths.DBPath, "—"), storageInner),
		m.kvRow("Layout", nonEmpty(string(st.Paths.Layout), "—"), storageInner),
		m.kvRow("Data Dir", nonEmpty(st.Paths.DataDir, "—"), storageInner),
		m.kvRow("Config Dir", nonEmpty(st.Paths.ConfigDir, "—"), storageInner),
		m.kvRow("Database", dbStatusText, storageInner),
		m.kvRow("WAL File", walStatusText, storageInner),
		m.kvRow("SHM / Lock", fmt.Sprintf("shm:%v  writer.lock:%v", st.SHMExists, st.WriterLockExists), storageInner),
	}
	storageCard := t.Card.Width(storageCardWidth).Render(strings.Join(storageLines, "\n"))

	runtimeInner := max(runtimeCardWidth-4, 20)
	now := m.opts.Now()
	heartbeatVal := "◌ Not detected"
	if m.markers.HasHeartbeat {
		ageMs := now.UnixMilli() - m.markers.HeartbeatMs
		if ageMs < daemonHeartbeatMaxMs {
			heartbeatVal = "● Active (" + formatRelativeMs(m.markers.HeartbeatMs, now) + ")"
		} else {
			heartbeatVal = "◌ Idle (" + formatRelativeMs(m.markers.HeartbeatMs, now) + ")"
		}
	}
	lastBuildVal := "—"
	if m.markers.HasLastBuild {
		lastBuildVal = formatRelativeMs(m.markers.LastBuildMs, now)
	}
	walWatchVal := "◌ Inactive"
	if m.store != nil {
		if m.opts.DisableWatch {
			walWatchVal = "◌ Disabled"
		} else if m.walErr != nil {
			walWatchVal = "✕ " + truncateWidth(m.walErr.Error(), 24)
		} else {
			walWatchVal = fmt.Sprintf("● Watching (%d updates)", m.walUpdates)
		}
	}
	driverVal := strings.TrimSpace(st.DriverName + " " + st.DriverVersion)
	runtimeLines := []string{
		t.ModalSection.Render("SQLITE RUNTIME & DAEMON"),
		m.kvRow("Driver", nonEmpty(driverVal, store.DriverName+" "+store.DriverVersion), runtimeInner),
		m.kvRow("SQLite", nonEmpty(st.SQLiteVersion, "—"), runtimeInner),
		m.kvRow("Journal Mode", nonEmpty(st.JournalMode, "—"), runtimeInner),
		m.kvRow("Access Mode", "read-only WAL (query_only=1)", runtimeInner),
		m.kvRow("Heartbeat", heartbeatVal, runtimeInner),
		m.kvRow("Last Build", lastBuildVal, runtimeInner),
		m.kvRow("WAL Watcher", walWatchVal, runtimeInner),
	}
	if m.opts.Version != "" {
		runtimeLines = append(runtimeLines, m.kvRow("TUI Version", m.opts.Version, runtimeInner))
	}
	runtimeCard := t.Card.Width(runtimeCardWidth).Render(strings.Join(runtimeLines, "\n"))

	if sideBySide {
		// Harmonize card heights visually when side-by-side.
		cardH := max(lipgloss.Height(storageCard), lipgloss.Height(runtimeCard))
		storageCard = t.Card.Width(storageCardWidth).Height(cardH).Render(strings.Join(storageLines, "\n"))
		runtimeCard = t.Card.Width(runtimeCardWidth).Height(cardH).Render(strings.Join(runtimeLines, "\n"))
		sections = append(sections, lipgloss.JoinHorizontal(lipgloss.Top, storageCard, " ", runtimeCard))
	} else {
		sections = append(sections, storageCard, runtimeCard)
	}

	// Interactive actions card
	actInner := max(width-4, 24)
	neverIdxBadge := t.WarnBadge.Render("◌ OFF")
	neverIdxHint := "Create .metadata_never_index to keep Spotlight off Obelisk data"
	if st.MetadataNeverIndexPresent {
		neverIdxBadge = t.OKBadge.Render("● PROTECTED")
		neverIdxHint = "Remove .metadata_never_index marker (" + st.Paths.MetadataNeverIndexPath + ")"
	}

	buildBadge := t.Chip.Render("READY")
	if m.buildRunning {
		buildBadge = t.InfoBadge.Render("◌ RUNNING")
	} else if m.lastBuildErr != nil {
		buildBadge = t.ErrBadge.Render("✕ FAILED")
	} else if m.lastBuildResult != nil {
		buildBadge = t.OKBadge.Render("✓ DONE")
	}

	controlRow := func(keyChar, label, badge, hint string) string {
		keyPill := t.TabActive.Render(" " + keyChar + " ")
		lblCol := padRight(t.FieldValue.Render(label), 22)
		badgeCol := padRight(badge, 14)
		usedW := lipgloss.Width(keyPill) + 2 + 22 + 2 + 14 + 2
		hintW := max(actInner-usedW, 10)
		return keyPill + "  " + lblCol + "  " + badgeCol + "  " + t.MetaText.Render(truncateWidth(hint, hintW))
	}

	actLines := []string{
		t.ModalSection.Render("CONTROLS"),
		"",
		controlRow("n", "Spotlight Exclusion", neverIdxBadge, neverIdxHint),
		controlRow("f", "Reveal Database Path", t.Chip.Render("FILE MANAGER"), nonEmpty(st.Paths.DBPath, st.Paths.DataDir)),
		controlRow("b", "Trigger Index Build", buildBadge, "Runs `obelisk --build` asynchronously without blocking UI"),
	}
	sections = append(sections, t.CardAccent.Width(width).Render(strings.Join(actLines, "\n")))

	// Live build output card if a build is running or has completed
	if m.buildRunning || m.lastBuildResult != nil || m.lastBuildErr != nil {
		sections = append(sections, m.renderBuildOutputCard(width))
	}

	return strings.Join(sections, "\n\n")
}

func (m *Model) renderBuildOutputCard(width int) string {
	t := m.theme
	innerW := max(width-4, 20)
	if m.buildRunning {
		body := t.InfoBadge.Render("◌ BUILDING") + " " + t.BodyText.Render("Running `obelisk --build` in background…")
		return t.CardSky.Width(width).Render(body)
	}
	lines := []string{}
	if m.lastBuildErr != nil {
		exitCode := -1
		if m.lastBuildResult != nil {
			exitCode = m.lastBuildResult.ExitCode
		}
		lines = append(lines, t.ErrBadge.Render(fmt.Sprintf("✕ BUILD FAILED (exit %d)", exitCode))+" "+t.MetaText.Render(m.lastBuildErr.Error()))
	} else if m.lastBuildResult != nil {
		cmdLine := strings.TrimSpace(m.lastBuildResult.Command + " " + strings.Join(m.lastBuildResult.Args, " "))
		lines = append(lines, t.OKBadge.Render("✓ BUILD SUCCEEDED")+" "+
			t.MetaText.Render(fmt.Sprintf("%s · %s", cmdLine, m.lastBuildResult.Duration.Round(time.Millisecond))))
	}
	if m.lastBuildResult != nil {
		if out := strings.TrimSpace(m.lastBuildResult.Stdout); out != "" {
			lines = append(lines, t.FieldLabel.Render("stdout:"), m.renderCompactPayload(out, innerW, 10))
		}
		if errOut := strings.TrimSpace(m.lastBuildResult.Stderr); errOut != "" {
			lines = append(lines, t.FieldLabel.Render("stderr:"), m.renderCompactPayload(errOut, innerW, 10))
		}
	}
	cardStyle := t.Card
	if m.lastBuildErr != nil {
		cardStyle = t.ToolErrBox
	}
	return cardStyle.Width(width).Render(strings.Join(lines, "\n"))
}

func (m *Model) renderMissingDBWorkspace(tabName string) string {
	t := m.theme
	bodyH := m.bodyHeight()
	innerW := max(m.width-4, 24)
	lines := []string{
		t.WarnBadge.Render("◌ NO DATABASE OPEN") + " " + t.PaneTitle.Render(tabName+" unavailable until indexed"),
		"",
		t.BodyText.Render("Resolved DB path: " + nonEmpty(m.paths.DBPath, "(unresolved)")),
		t.MetaText.Render("Switch to [3] Settings and press [b] to run `obelisk --build`, or run it from your terminal."),
	}
	body := t.CardWarn.Width(min(innerW, 88)).Render(strings.Join(lines, "\n"))
	placed := lipgloss.Place(innerW, max(bodyH-2, 4), lipgloss.Center, lipgloss.Center, body)
	return t.PaneInactive.Width(m.width).Height(bodyH).Render(placed)
}

func (m *Model) kvRow(label, value string, innerW int) string {
	t := m.theme
	const labelW = 14
	lbl := padRight(t.FieldLabel.Render(label), labelW)
	valW := max(innerW-labelW-1, 8)
	clean := sanitizeUntrusted(value)
	if lipgloss.Width(clean) <= valW {
		return lbl + " " + t.FieldValue.Render(clean)
	}
	// Wrap long paths/hashes cleanly across continuation lines so full evidence stays auditable.
	wrapped := wrapPlainText(clean, valW)
	indent := strings.Repeat(" ", labelW+1)
	out := make([]string, 0, len(wrapped))
	for i, wl := range wrapped {
		if i == 0 {
			out = append(out, lbl+" "+t.FieldValue.Render(wl))
		} else {
			out = append(out, indent+t.FieldValue.Render(wl))
		}
	}
	return strings.Join(out, "\n")
}

// -----------------------------------------------------------------------------
// Bottom Status & Key-Hint Bar (1 line)
// -----------------------------------------------------------------------------

func (m *Model) renderFooter() string {
	t := m.theme

	type hint struct {
		key   string
		label string
	}
	var hints []hint
	switch {
	case m.showHelp:
		hints = []hint{{"?/Esc", "close help"}, {"Ctrl+C", "quit"}}
	case m.showSubagentPicker:
		hints = []hint{{"j/k", "select"}, {"Enter", "inspect"}, {"Esc", "cancel"}}
	case m.searchActive:
		hints = []hint{{"Type", "live filter"}, {"Enter", "commit"}, {"Esc", "clear & exit"}}
	case m.activeTab == TabSessions:
		if m.activeSubagentID != "" {
			hints = []hint{
				{"j/k", "scroll"}, {"t", "thinking"}, {"a", "subagents"}, {"Esc", "parent"}, {"?", "help"}, {"q", "quit"},
			}
		} else {
			hints = []hint{
				{"j/k", "move"}, {"Tab", "pane"}, {"/", "search"}, {"s", "source"},
				{"p", "project"}, {"o", "sort"}, {"t", "thinking"}, {"a", "subagents"},
				{"?", "help"}, {"q", "quit"},
			}
		}
	case m.activeTab == TabMemories:
		hints = []hint{
			{"j/k", "move"}, {"Tab", "pane"}, {"/", "search"}, {"m", "status"},
			{"g", "open session"}, {"?", "help"}, {"q", "quit"},
		}
	case m.activeTab == TabSettings:
		hints = []hint{
			{"n", "never-index"}, {"f", "reveal db"}, {"b", "build"}, {"r", "refresh"},
			{"j/k", "scroll"}, {"?", "help"}, {"q", "quit"},
		}
	}

	sep := t.FooterSep.Render(" · ")
	var toastStr string
	if m.toast != "" {
		toastMax := max(m.width/3, 18)
		txt := truncateWidth(m.toast, toastMax)
		switch m.toastKind {
		case toastOK:
			toastStr = t.ToastOK.Render("✓ " + txt)
		case toastErr:
			toastStr = t.ToastErr.Render("✕ " + txt)
		default:
			toastStr = t.ToastInfo.Render("◈ " + txt)
		}
	}

	availHintsW := m.width
	if toastStr != "" {
		availHintsW = max(m.width-lipgloss.Width(toastStr)-2, 12)
	}

	parts := make([]string, 0, len(hints))
	used := 0
	for _, h := range hints {
		chip := t.FooterKey.Render(h.key) + " " + t.FooterLabel.Render(h.label)
		cw := lipgloss.Width(chip)
		sw := 0
		if len(parts) > 0 {
			sw = lipgloss.Width(sep)
		}
		if used+sw+cw > availHintsW {
			break
		}
		parts = append(parts, chip)
		used += sw + cw
	}
	left := strings.Join(parts, sep)
	if toastStr == "" {
		return padRight(left, m.width)
	}
	gap := max(m.width-lipgloss.Width(left)-lipgloss.Width(toastStr), 1)
	return padRight(left+strings.Repeat(" ", gap)+toastStr, m.width)
}

// -----------------------------------------------------------------------------
// Crisp Modal Overlays (? Help & Multi-Subagent Switcher)
// -----------------------------------------------------------------------------

func (m *Model) renderHelpModal() string {
	t := m.theme
	modalW := min(max(m.width-8, 48), 78)
	innerW := max(modalW-6, 36)

	entry := func(k, desc string) string {
		return fmt.Sprintf("  %s  %s",
			padRight(t.FooterKey.Render(k), 14),
			t.FieldValue.Render(truncateWidth(desc, max(innerW-18, 12))),
		)
	}

	lines := []string{
		t.BrandMark.Render("◈ ") + t.ModalTitle.Render("Obelisk Keyboard Reference"),
		horizontalRule(t, innerW),
		t.ModalSection.Render("GLOBAL"),
		entry("1 / 2 / 3", "Switch between Sessions, Memories, and Settings"),
		entry("Tab", "Switch focus between list and detail panes"),
		entry("r", "Manual refresh from SQLite WAL snapshot"),
		entry("?", "Toggle this help modal"),
		entry("q / Ctrl+C", "Quit cleanly"),
		"",
		t.ModalSection.Render("SESSIONS"),
		entry("j / k  ↑ / ↓", "Move selection (list) or scroll timeline (detail)"),
		entry("Enter / l", "Open session detail pane"),
		entry("/", "Live FTS5 full-text search (messages_fts)"),
		entry("s / p / o / i", "Cycle source, project, sort order, quiet sessions"),
		entry("t", "Expand or collapse thinking blocks"),
		entry("a", "Inspect subagent timeline (Esc / Backspace returns)"),
		"",
		t.ModalSection.Render("MEMORIES & SETTINGS"),
		entry("m", "Cycle Memories status (Active → Archived → All)"),
		entry("g", "Jump from selected memory to source session"),
		entry("n / f / b", "Toggle .metadata_never_index, reveal DB, run build"),
		"",
		t.MetaText.Render("Press ? or Esc to close"),
	}

	return t.ModalBox.Width(modalW).Render(strings.Join(lines, "\n"))
}

func (m *Model) renderSubagentPickerModal() string {
	t := m.theme
	modalW := min(max(m.width-12, 44), 72)
	innerW := max(modalW-6, 32)

	lines := []string{
		t.SubagentTitle.Render("↳ Select Subagent to Inspect"),
		horizontalRule(t, innerW),
	}
	for i, sub := range m.parentSubagents {
		prefix := "  "
		if i == m.subagentCursor {
			prefix = t.RowCursor.Render("▎ ")
		}
		label := sanitizeUntrusted(sub.AgentID)
		if sub.AgentType != "" {
			label += " [" + sanitizeUntrusted(sub.AgentType) + "]"
		}
		if sub.Description != "" {
			label += " — " + singleLine(sub.Description)
		}
		row := prefix + truncateWidth(label, max(innerW-2, 12))
		if i == m.subagentCursor {
			row = t.RowSelected.Width(innerW).Render(t.RowTitleSel.Render(row))
		} else {
			row = t.FieldValue.Render(row)
		}
		lines = append(lines, row)
	}
	lines = append(lines, "", t.MetaText.Render("j/k move · Enter inspect · Esc cancel"))
	return t.ModalBox.Width(modalW).Render(strings.Join(lines, "\n"))
}

func formatScrollIndicator(total, visible int, pct float64) string {
	if total <= 0 || total <= visible {
		return "ALL"
	}
	if pct <= 0.001 {
		return "TOP"
	}
	if pct >= 0.999 {
		return "END"
	}
	return fmt.Sprintf("%d%%", int(pct*100+0.5))
}
