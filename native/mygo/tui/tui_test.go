// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package tui

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"

	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
)

// stripANSI removes ANSI CSI/OSC escape sequences so assertions verify human-visible text.
func stripANSI(s string) string {
	return sanitizeUntrusted(s)
}

func keyRune(r rune) tea.KeyPressMsg {
	return tea.KeyPressMsg{Code: r, Text: string(r)}
}

func keySpecial(code rune) tea.KeyPressMsg {
	return tea.KeyPressMsg{Code: code}
}

func sendKey(m *Model, msg tea.KeyPressMsg) tea.Cmd {
	_, cmd := m.Update(msg)
	return cmd
}

func typeString(m *Model, s string) {
	for _, r := range s {
		sendKey(m, keyRune(r))
	}
}

func resize(m *Model, w, h int) {
	m.Update(tea.WindowSizeMsg{Width: w, Height: h})
}

func openFixtureModel(t *testing.T, fopts testutil.FixtureOptions, mopts func(*Options)) (*Model, *testutil.SeededFixture, *store.Store) {
	t.Helper()
	fix := testutil.SeedFixtureDB(t, fopts)
	st, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		t.Fatalf("store.Open: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })

	opts := Options{
		Store:        st,
		DisableWatch: true,
		Version:      "test-1.0",
	}
	if mopts != nil {
		mopts(&opts)
	}
	m := New(opts)
	t.Cleanup(func() { _ = m.Close() })
	resize(m, 140, 42)
	return m, fix, st
}

func TestInitialCatalogueOrderingAndResponsiveLayout(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{ExtendedMemorySchema: true}, nil)

	// Verify exact descending catalogue order (quiet session excluded by default).
	wantOrder := []string{
		testutil.SessionClaudeID,
		testutil.SessionCodexID,
		testutil.SessionKimiID,
		testutil.SessionPiID,
	}
	if len(m.sessions) != len(wantOrder) {
		t.Fatalf("got %d sessions, want %d", len(m.sessions), len(wantOrder))
	}
	for i, wantID := range wantOrder {
		if m.sessions[i].ID != wantID {
			t.Errorf("session[%d] = %s, want %s", i, m.sessions[i].ID, wantID)
		}
	}

	// Wide layout (140x42): master list AND detail timeline appear side-by-side.
	resize(m, 140, 42)
	v := m.View()
	if !v.AltScreen {
		t.Error("expected tea.View.AltScreen = true")
	}
	widePlain := stripANSI(v.Content)
	for _, want := range []string{
		"◈ OBELISK",
		"[1] Sessions",
		"[2] Memories",
		"[3] Settings",
		"● WAL",
		"Implement WAL read-only viewer",
		"Port session-detail seam to Go",
		"Synthesizer DSP experiments",
		"Branch compaction verification",
		"Please inspect the WAL reader and fix FTS5 snippet quoting.",
	} {
		if !strings.Contains(widePlain, want) {
			t.Errorf("wide view missing expected text %q", want)
		}
	}
	if strings.Contains(widePlain, "Quiet background ping") {
		t.Error("quiet session should be excluded by default")
	}

	// Verify rendered frame fits exact terminal dimensions (42 rows x <= 140 cols).
	wideLines := strings.Split(v.Content, "\n")
	if len(wideLines) != 42 {
		t.Errorf("wide layout height = %d lines, want 42", len(wideLines))
	}
	for i, line := range wideLines {
		if lw := lipgloss.Width(line); lw > 140 {
			t.Errorf("wide layout line %d exceeds width 140: got %d", i+1, lw)
		}
	}

	// Narrow layout (80x28): single-pane list first, Enter opens detail, Esc returns to list.
	resize(m, 80, 28)
	narrowListView := m.View().Content
	if gotH := len(strings.Split(narrowListView, "\n")); gotH != 28 {
		t.Errorf("narrow list height = %d lines, want 28", gotH)
	}
	narrowList := stripANSI(narrowListView)
	if !strings.Contains(narrowList, "Implement WAL read-only viewer") {
		t.Error("narrow list missing top session title")
	}
	if strings.Contains(narrowList, "Please inspect the WAL reader and fix FTS5 snippet quoting.") {
		t.Error("narrow list should not show detail timeline simultaneously")
	}

	// Press Enter to open detail pane on narrow screen.
	sendKey(m, keySpecial(tea.KeyEnter))
	if m.FocusPane() != PaneDetail {
		t.Fatalf("expected PaneDetail focus after Enter, got %v", m.FocusPane())
	}
	narrowDetailView := m.View().Content
	narrowDetailLines := strings.Split(narrowDetailView, "\n")
	if len(narrowDetailLines) != 28 {
		t.Errorf("narrow detail height = %d lines, want 28", len(narrowDetailLines))
	}
	narrowDetail := stripANSI(narrowDetailView)
	if !strings.Contains(narrowDetail, "Please inspect the WAL reader and fix FTS5 snippet quoting.") {
		t.Error("narrow detail missing session message text")
	}
	for i, line := range narrowDetailLines {
		if lw := lipgloss.Width(line); lw > 80 {
			t.Errorf("narrow detail line %d exceeds width 80: got %d", i+1, lw)
		}
	}

	// Press Esc to return cleanly to list pane on narrow screen.
	sendKey(m, keySpecial(tea.KeyEscape))
	if m.FocusPane() != PaneList {
		t.Fatalf("expected PaneList focus after Esc on narrow screen, got %v", m.FocusPane())
	}
}

func TestFTS5SearchFlowAndSnippetHighlight(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{}, nil)

	// Activate search with '/'
	sendKey(m, keyRune('/'))
	if !m.searchActive {
		t.Fatal("expected searchActive=true after pressing '/'")
	}

	// Type hyphenated FTS5 query (exercises messages_fts safe quoting too!)
	typeString(m, "writer-lease")
	sendKey(m, keySpecial(tea.KeyEnter))
	if m.searchActive {
		t.Fatal("expected searchActive=false after pressing Enter")
	}

	if len(m.sessions) != 1 || m.sessions[0].ID != testutil.SessionCodexID {
		t.Fatalf("expected only %s for query 'writer-lease', got %+v", testutil.SessionCodexID, m.sessions)
	}
	if m.sessions[0].MatchSnippet == "" {
		t.Fatal("expected non-empty FTS5 MatchSnippet on matched session")
	}

	rendered := stripANSI(m.View().Content)
	if !strings.Contains(rendered, "Port session-detail seam to Go") {
		t.Error("search result missing expected Codex session title")
	}
	if !strings.Contains(rendered, "writer-lease") {
		t.Error("search view missing highlighted FTS5 snippet / query")
	}

	// Esc clears active search filter and restores full catalogue.
	sendKey(m, keySpecial(tea.KeyEscape))
	if m.sessionQuery != "" {
		t.Fatalf("expected cleared sessionQuery after Esc, got %q", m.sessionQuery)
	}
	if len(m.sessions) != 4 {
		t.Fatalf("expected 4 restored sessions after clearing search, got %d", len(m.sessions))
	}
}

func TestFiltersAndSortOrder(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{}, nil)

	// Cycle source filter ('s') through every discovered source back to "all".
	if len(m.sources) < 5 {
		t.Fatalf("expected 'all' + 4 sources, got %v", m.sources)
	}
	seenSources := map[string]bool{}
	for range len(m.sources) - 1 {
		sendKey(m, keyRune('s'))
		src := m.currentSource()
		seenSources[src] = true
		if len(m.sessions) == 0 {
			t.Errorf("expected at least 1 session for source %q", src)
		}
		for _, s := range m.sessions {
			if s.Source != src {
				t.Errorf("session %s has source %q, want %q", s.ID, s.Source, src)
			}
		}
	}
	// One more press returns to "all".
	sendKey(m, keyRune('s'))
	if m.currentSource() != "all" || len(m.sessions) != 4 {
		t.Fatalf("expected reset to source=all with 4 sessions, got source=%s count=%d", m.currentSource(), len(m.sessions))
	}

	// Cycle project filter ('p').
	sendKey(m, keyRune('p'))
	proj := m.currentProject()
	if proj == "all" {
		t.Fatal("expected project filter to advance off 'all'")
	}
	for _, s := range m.sessions {
		if s.Project != proj {
			t.Errorf("session %s has project %q, want %q", s.ID, s.Project, proj)
		}
	}
	// Reset back to all projects.
	for m.currentProject() != "all" {
		sendKey(m, keyRune('p'))
	}

	// Toggle sort order ('o'): newest -> oldest -> newest.
	if m.sessions[0].ID != testutil.SessionClaudeID {
		t.Fatalf("expected newest first %s, got %s", testutil.SessionClaudeID, m.sessions[0].ID)
	}
	sendKey(m, keyRune('o'))
	if m.sessions[0].ID != testutil.SessionPiID {
		t.Fatalf("expected oldest first %s after 'o', got %s", testutil.SessionPiID, m.sessions[0].ID)
	}
	sendKey(m, keyRune('o'))
	if m.sessions[0].ID != testutil.SessionClaudeID {
		t.Fatalf("expected newest first %s after second 'o', got %s", testutil.SessionClaudeID, m.sessions[0].ID)
	}

	// Toggle quiet sessions ('i').
	sendKey(m, keyRune('i'))
	if len(m.sessions) != 5 {
		t.Fatalf("expected 5 sessions with quiet enabled, got %d", len(m.sessions))
	}
	sendKey(m, keyRune('i'))
	if len(m.sessions) != 4 {
		t.Fatalf("expected 4 sessions with quiet disabled, got %d", len(m.sessions))
	}
}

func TestSessionDetailTimelineThinkingDiffTerminalWorkflowAndSubagentDrilldown(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{}, nil)

	// Full timeline content rendered into sessionVP for SessionClaudeID.
	timelineCollapsed := stripANSI(m.sessionVP.GetContent())

	// 1. ADR-0007 visible-only: inactive, hidden, and inactive summaries MUST NOT appear.
	for _, forbidden := range []string{
		"inactive_sentinel_xyz",
		"hidden_sentinel_xyz",
		"Old superseded summary.",
	} {
		if strings.Contains(timelineCollapsed, forbidden) {
			t.Errorf("timeline leaked non-visible record %q", forbidden)
		}
	}

	// 2. Diff lines, terminal commands, error badge, skill instructions, workflow, visible summary.
	for _, required := range []string{
		"Please inspect the WAL reader and fix FTS5 snippet quoting.",
		"I will review the database opener and patch the diff formatter.",
		"THINKING · collapsed",
		`mode := "rw"`,
		`mode := "ro"`,
		`queryOnly := true`,
		"$ go test ./store/...",
		"$ go test -race ./bad",
		"✕ ERROR",
		"SKILL INSTRUCTIONS",
		"Verify ADR 0007 conformance.",
		"WORKFLOW verify-suite",
		"compile",
		"race-check",
		"SUBAGENT sub-claude-01",
		"Implemented read-only WAL store and tests.",
	} {
		if !strings.Contains(timelineCollapsed, required) {
			t.Errorf("session timeline missing expected content %q", required)
		}
	}

	// Thinking text must NOT be shown while collapsed.
	if strings.Contains(timelineCollapsed, "Check WAL mode=ro semantics before editing.") {
		t.Error("thinking content should be hidden while collapsed")
	}

	// 3. Toggle thinking ('t') expands thinking text.
	sendKey(m, keyRune('t'))
	if !m.ShowThinking() {
		t.Fatal("expected ShowThinking() == true after pressing 't'")
	}
	timelineExpanded := stripANSI(m.sessionVP.GetContent())
	if !strings.Contains(timelineExpanded, "Check WAL mode=ro semantics before editing.") {
		t.Error("expanded timeline missing thinking block text")
	}
	sendKey(m, keyRune('t'))
	if m.ShowThinking() {
		t.Fatal("expected ShowThinking() == false after second 't'")
	}

	// 4. Subagent drilldown ('a') -> breadcrumb + subagent timeline -> Esc back to parent.
	sendKey(m, keyRune('a'))
	if m.ActiveSubagentID() != testutil.SubagentPrimaryID {
		t.Fatalf("expected ActiveSubagentID=%s, got %q", testutil.SubagentPrimaryID, m.ActiveSubagentID())
	}
	subFrame := stripANSI(m.View().Content)
	subTimeline := stripANSI(m.sessionVP.GetContent())
	if !strings.Contains(subFrame, "▸ Subagent "+testutil.SubagentPrimaryID) {
		t.Errorf("expected subagent breadcrumb in view, got:\n%s", subFrame)
	}
	if !strings.Contains(subTimeline, "All three FTS5 triggers are healthy.") {
		t.Errorf("expected subagent assistant message in timeline")
	}
	if strings.Contains(subTimeline, "subagent_hidden_sentinel") {
		t.Error("subagent timeline leaked hidden message")
	}

	// Esc returns cleanly to parent session.
	sendKey(m, keySpecial(tea.KeyEscape))
	if m.ActiveSubagentID() != "" {
		t.Fatalf("expected ActiveSubagentID cleared after Esc, got %q", m.ActiveSubagentID())
	}
	parentTimeline := stripANSI(m.sessionVP.GetContent())
	if !strings.Contains(parentTimeline, "Please inspect the WAL reader and fix FTS5 snippet quoting.") {
		t.Error("expected parent session timeline restored after Esc")
	}
}

func TestMultiSubagentPickerDrilldown(t *testing.T) {
	m, fix, _ := openFixtureModel(t, testutil.FixtureOptions{KeepWriterOpen: true}, nil)

	// Insert a second subagent + message on SessionClaudeID.
	_, err := fix.WriterDB.Exec(`
		INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
		VALUES ('sub-claude-02', ?, 'tc-c-subagent', 'verifier', 'Verify WAL isolation', 800, 150)`,
		testutil.SessionClaudeID)
	if err != nil {
		t.Fatalf("insert second subagent: %v", err)
	}
	_, err = fix.WriterDB.Exec(`
		INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
		VALUES ('sub2-msg-1', ?, 'assistant', '2026-11-10T10:05:20.000Z', 'assistant', 'Second subagent verified WAL isolation.', 'text', 0, 'visible', 1, 'sub-claude-02', 'claude')`,
		testutil.SessionClaudeID)
	if err != nil {
		t.Fatalf("insert second subagent message: %v", err)
	}

	// Reload via WALChangedMsg and press 'a' to open picker.
	m.Update(WALChangedMsg{Event: store.ChangeEvent{Reason: "wal_changed"}})
	sendKey(m, keyRune('a'))
	if !m.showSubagentPicker {
		t.Fatal("expected multi-subagent picker overlay to open")
	}
	pickerView := stripANSI(m.View().Content)
	if !strings.Contains(pickerView, "Select Subagent to Inspect") || !strings.Contains(pickerView, "sub-claude-02") {
		t.Error("picker view missing expected subagents")
	}

	// Move down to sub-claude-02 and press Enter.
	sendKey(m, keyRune('j'))
	sendKey(m, keySpecial(tea.KeyEnter))
	if m.showSubagentPicker {
		t.Fatal("expected picker closed after Enter")
	}
	if m.ActiveSubagentID() != "sub-claude-02" {
		t.Fatalf("expected sub-claude-02 active, got %q", m.ActiveSubagentID())
	}
	if !strings.Contains(stripANSI(m.sessionVP.GetContent()), "Second subagent verified WAL isolation.") {
		t.Error("expected second subagent message rendered")
	}
}

func TestMemoriesViewSyncFieldsAndProvenanceJump(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{ExtendedMemorySchema: true}, nil)

	// Switch to Memories tab ('2').
	sendKey(m, keyRune('2'))
	if m.ActiveTab() != TabMemories {
		t.Fatalf("expected TabMemories, got %v", m.ActiveTab())
	}
	if m.memoryStatus != store.MemoryStatusActive {
		t.Fatalf("expected initial Active memory filter, got %s", m.memoryStatus)
	}
	// Extended fixture has 3 active memories (active file + 2 inline) and 1 archived.
	if len(m.memories) != 3 {
		t.Fatalf("expected 3 active memories, got %d", len(m.memories))
	}

	// Verify sync-ready fields & body in memory detail viewport.
	detail := stripANSI(m.memoryVP.GetContent())
	for _, want := range []string{
		"SYNC-READY METADATA & PROVENANCE",
		"ID",
		"Updated At",
		"Deleted At",
		"Content Hash",
		"Body Source",
		"Local Path",
	} {
		if !strings.Contains(detail, want) {
			t.Errorf("memory detail missing sync-ready field %q", want)
		}
	}

	// Cycle 'm' to Archived -> verifies archived memory tombstone & reason.
	sendKey(m, keyRune('m'))
	if m.memoryStatus != store.MemoryStatusArchived {
		t.Fatalf("expected Archived filter after 'm', got %s", m.memoryStatus)
	}
	if len(m.memories) != 1 || m.memories[0].ID != testutil.MemoryArchivedID {
		t.Fatalf("expected only %s in Archived view, got %+v", testutil.MemoryArchivedID, m.memories)
	}
	archivedView := stripANSI(m.View().Content)
	archivedDetail := stripANSI(m.memoryVP.GetContent())
	for _, want := range []string{
		"ARCHIVED",
		testutil.MemoryArchivedID,
		"2026-11-10 10:20:00 UTC",
		"Superseded by ADR 0007",
		"Legacy parser note archived after ADR 0007",
	} {
		if !strings.Contains(archivedView+archivedDetail, want) {
			t.Errorf("archived memory view missing %q", want)
		}
	}

	// Provenance jump ('g') from MemoryArchivedID jumps directly to SessionCodexID in Sessions tab!
	sendKey(m, keyRune('g'))
	if m.ActiveTab() != TabSessions {
		t.Fatalf("expected TabSessions after provenance jump 'g', got %v", m.ActiveTab())
	}
	if m.SelectedSessionID() != testutil.SessionCodexID {
		t.Fatalf("expected SelectedSessionID=%s after provenance jump, got %q", testutil.SessionCodexID, m.SelectedSessionID())
	}
	if !strings.Contains(stripANSI(m.sessionVP.GetContent()), "Applying unified patch for exact phrase match") {
		t.Error("expected Codex session timeline loaded after provenance jump")
	}

	// Return to Memories and verify 'm' cycles Archived -> All -> Active and search works.
	sendKey(m, keyRune('2'))
	sendKey(m, keyRune('m'))
	if m.memoryStatus != store.MemoryStatusAll || len(m.memories) != 4 {
		t.Fatalf("expected All memories (4), got status=%s count=%d", m.memoryStatus, len(m.memories))
	}

	sendKey(m, keyRune('/'))
	typeString(m, "concurrency")
	sendKey(m, keySpecial(tea.KeyEnter))
	if len(m.memories) != 1 || m.memories[0].ID != testutil.MemoryActiveID {
		t.Fatalf("expected memories_fts search to match %s, got %+v", testutil.MemoryActiveID, m.memories)
	}
	if !strings.Contains(stripANSI(m.memoryVP.GetContent()), "Always open obelisk.sqlite with mode=ro") {
		t.Error("expected on-disk memory markdown body rendered")
	}
}

func TestSettingsViewActionsNeverIndexRevealAndBuild(t *testing.T) {
	var revealedPath string
	var buildCalled bool
	var capturedHome string

	m, fix, _ := openFixtureModel(t, testutil.FixtureOptions{}, func(o *Options) {
		o.RevealPath = func(path string) error {
			revealedPath = path
			return nil
		}
		o.TriggerBuild = func(ctx context.Context, opts store.BuildOptions) (store.BuildResult, error) {
			buildCalled = true
			capturedHome = opts.ObeliskHome
			return store.BuildResult{
				Command:  "obelisk",
				Args:     []string{"--build"},
				Stdout:   "Indexed 4 sessions cleanly",
				ExitCode: 0,
				Duration: 42 * time.Millisecond,
			}, nil
		}
	})

	// Switch to Settings tab ('3').
	sendKey(m, keyRune('3'))
	if m.ActiveTab() != TabSettings {
		t.Fatalf("expected TabSettings, got %v", m.ActiveTab())
	}

	settingsText := stripANSI(m.settingsVP.GetContent())
	if !containsWrappedPath(settingsText, fix.DBPath) {
		t.Errorf("settings view missing DB path %q:\n%s", fix.DBPath, settingsText)
	}
	for _, want := range []string{
		"github.com/liustack/sqlite",
		"v0.10.0",
		"wal",
		"read-only WAL",
	} {
		if !strings.Contains(settingsText, want) {
			t.Errorf("settings view missing %q", want)
		}
	}

	// 1. Toggle .metadata_never_index on ('n') -> creates real file on disk!
	markerPath := filepath.Join(fix.Dir, ".metadata_never_index")
	if _, err := os.Stat(markerPath); !os.IsNotExist(err) {
		t.Fatalf("expected %s absent initially", markerPath)
	}
	sendKey(m, keyRune('n'))
	if _, err := os.Stat(markerPath); err != nil {
		t.Fatalf("expected %s created after pressing 'n': %v", markerPath, err)
	}
	if !strings.Contains(stripANSI(m.settingsVP.GetContent()), "PROTECTED") {
		t.Error("expected PROTECTED badge after enabling .metadata_never_index")
	}
	// Toggle off ('n') -> removes file on disk!
	sendKey(m, keyRune('n'))
	if _, err := os.Stat(markerPath); !os.IsNotExist(err) {
		t.Fatalf("expected %s removed after second 'n'", markerPath)
	}

	// 2. Reveal DB path ('f') via mock cmd.
	revealCmd := sendKey(m, keyRune('f'))
	if revealCmd == nil {
		t.Fatal("expected non-nil tea.Cmd from pressing 'f'")
	}
	revealMsg := revealCmd()
	m.Update(revealMsg)
	if revealedPath != fix.DBPath {
		t.Fatalf("RevealPath got %q, want %q", revealedPath, fix.DBPath)
	}

	// 3. Trigger async build ('b') via mock cmd.
	buildCmd := sendKey(m, keyRune('b'))
	if buildCmd == nil {
		t.Fatal("expected non-nil async tea.Cmd from pressing 'b'")
	}
	if !m.buildRunning {
		t.Fatal("expected buildRunning=true immediately after pressing 'b'")
	}
	if !strings.Contains(stripANSI(m.settingsVP.GetContent()), "RUNNING") {
		t.Error("expected RUNNING indicator while build is active")
	}

	buildMsg := buildCmd()
	m.Update(buildMsg)
	if m.buildRunning {
		t.Fatal("expected buildRunning=false after BuildFinishedMsg")
	}
	if !buildCalled {
		t.Fatal("expected TriggerBuild mock to be called")
	}
	if capturedHome != fix.Dir {
		t.Errorf("expected ObeliskHome=%q for custom DB path, got %q", fix.Dir, capturedHome)
	}
	afterBuild := stripANSI(m.settingsVP.GetContent())
	if !strings.Contains(afterBuild, "BUILD SUCCEEDED") || !strings.Contains(afterBuild, "Indexed 4 sessions cleanly") {
		t.Errorf("expected build success output in settings, got:\n%s", afterBuild)
	}
}

func TestWALChangeRefreshesNewSessionAndLiveWatcherClosesCleanly(t *testing.T) {
	m, fix, _ := openFixtureModel(t, testutil.FixtureOptions{KeepWriterOpen: true}, func(o *Options) {
		o.DisableWatch = false
		o.WatchInterval = 40 * time.Millisecond
		o.WatchDebounce = 15 * time.Millisecond
	})

	// Start real watcher via Init() and verify clean shutdown via Close().
	initCmd := m.Init()
	if initCmd == nil {
		t.Fatal("expected non-nil watcher tea.Cmd from Init()")
	}

	// Write a brand-new session to the live WAL database.
	_, err := fix.WriterDB.Exec(`
		INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source)
		VALUES ('sess-live-wal-999', 'Live WAL Indexed Session', 'obelisk', '/workspace/obelisk', '2026-11-11T12:00:00.000Z', '2026-11-11T12:05:00.000Z', 'main', '1.0.0', 1, '/logs/live.jsonl', 'claude')`)
	if err != nil {
		t.Fatalf("insert live session: %v", err)
	}

	// Drive WALChangedMsg directly into Update (deterministic).
	m.Update(WALChangedMsg{Event: store.ChangeEvent{Reason: "wal_changed", Timestamp: time.Now()}})
	if m.WALUpdates() != 1 {
		t.Fatalf("expected WALUpdates=1, got %d", m.WALUpdates())
	}
	if len(m.sessions) != 5 || m.sessions[0].ID != "sess-live-wal-999" {
		t.Fatalf("expected newly indexed session at top of catalogue, got %+v", m.sessions)
	}
	rendered := stripANSI(m.View().Content)
	if !strings.Contains(rendered, "Live WAL Indexed Session") || !strings.Contains(rendered, "WAL +1") {
		t.Error("expected updated WAL session and live WAL badge in view")
	}

	// Verify real watcher delivers an event or exits cleanly when Close() is called.
	if err := m.Close(); err != nil {
		t.Fatalf("Model.Close: %v", err)
	}
	// Closing a second time must be idempotent.
	if err := m.Close(); err != nil {
		t.Fatalf("second Model.Close: %v", err)
	}
}

func TestHelpModalOverlayOpenAndClose(t *testing.T) {
	m, _, _ := openFixtureModel(t, testutil.FixtureOptions{}, nil)

	sendKey(m, keyRune('?'))
	if !m.showHelp {
		t.Fatal("expected showHelp=true after pressing '?'")
	}
	helpView := stripANSI(m.View().Content)
	for _, want := range []string{
		"Obelisk Keyboard Reference",
		"GLOBAL",
		"SESSIONS",
		"MEMORIES & SETTINGS",
		"Live FTS5 full-text search",
	} {
		if !strings.Contains(helpView, want) {
			t.Errorf("help modal missing %q", want)
		}
	}

	sendKey(m, keySpecial(tea.KeyEscape))
	if m.showHelp {
		t.Fatal("expected showHelp=false after pressing Esc")
	}
	normalView := stripANSI(m.View().Content)
	if strings.Contains(normalView, "Obelisk Keyboard Reference") {
		t.Error("help modal should be dismissed after Esc")
	}
}

func TestMissingDBOnboardingAndReopenAfterBuild(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "obelisk.sqlite")
	paths := store.ObeliskPaths{
		Layout:                 store.LayoutCustom,
		ConfigDir:              dir,
		DataDir:                dir,
		DBPath:                 dbPath,
		MetadataNeverIndexPath: filepath.Join(dir, ".metadata_never_index"),
	}

	var openedStore *store.Store
	t.Cleanup(func() {
		if openedStore != nil {
			_ = openedStore.Close()
		}
	})

	m := New(Options{
		Store:        nil,
		Paths:        paths,
		MissingDBErr: store.ErrDBNotFound,
		DisableWatch: true,
		TriggerBuild: func(ctx context.Context, opts store.BuildOptions) (store.BuildResult, error) {
			if _, err := testutil.SeedFixtureAt(dir, testutil.FixtureOptions{}); err != nil {
				return store.BuildResult{ExitCode: 1}, err
			}
			return store.BuildResult{Command: "obelisk", Args: []string{"--build"}, Stdout: "Built DB", ExitCode: 0}, nil
		},
		OpenStore: func(ctx context.Context) (*store.Store, error) {
			st, err := store.Open(ctx, store.OpenOptions{DBPath: dbPath})
			if err != nil {
				return nil, err
			}
			openedStore = st
			return st, nil
		},
	})
	t.Cleanup(func() { _ = m.Close() })
	resize(m, 120, 36)

	if m.ActiveTab() != TabSettings {
		t.Fatalf("expected missing-DB mode to open on TabSettings, got %v", m.ActiveTab())
	}
	onboard := stripANSI(m.View().Content)
	if !strings.Contains(onboard, "INDEX NOT FOUND YET") || !containsWrappedPath(onboard, dbPath) {
		t.Errorf("expected calm onboarding guidance with dbPath %q, got:\n%s", dbPath, onboard)
	}

	// Run build via 'b' -> automatically opens newly seeded store!
	cmd := sendKey(m, keyRune('b'))
	if cmd == nil {
		t.Fatal("expected build cmd")
	}
	m.Update(cmd())
	if m.store == nil {
		t.Fatal("expected store to be reopened automatically after successful build")
	}
	if len(m.sessions) != 4 {
		t.Fatalf("expected 4 sessions loaded after onboarding build, got %d", len(m.sessions))
	}
}

// containsWrappedPath checks whether target appears verbatim or wrapped across
// consecutive lines inside a bordered card column (as happens with long macOS
// /var/folders/... temporary paths).
func containsWrappedPath(rendered, target string) bool {
	if strings.Contains(rendered, target) {
		return true
	}
	columns := map[int]*strings.Builder{}
	for _, line := range strings.Split(rendered, "\n") {
		parts := strings.Split(line, "│")
		for idx, part := range parts {
			compact := strings.Join(strings.Fields(part), "")
			if compact == "" {
				continue
			}
			b := columns[idx]
			if b == nil {
				b = &strings.Builder{}
				columns[idx] = b
			}
			b.WriteString(compact)
		}
	}
	compactTarget := strings.Join(strings.Fields(target), "")
	for _, b := range columns {
		if strings.Contains(b.String(), compactTarget) {
			return true
		}
	}
	return false
}

func TestSanitizeUntrustedStripsEscapeSequences(t *testing.T) {
	raw := "hello \x1b[31mred\x1b[0m \x1b]0;evil-title\x07world\tline\nnext"
	got := sanitizeUntrusted(raw)
	want := "hello red world  line\nnext"
	if got != want {
		t.Fatalf("sanitizeUntrusted = %q, want %q", got, want)
	}
}

func TestADR0007ZeroProviderBranchingInTUI(t *testing.T) {
	// Ensure no production .go file in tui/ branches on provider names.
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatalf("glob *.go: %v", err)
	}
	forbidden := []string{`"claude"`, `"codex"`, `"kimi"`, `"pi"`}
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		data, err := os.ReadFile(f)
		if err != nil {
			t.Fatalf("read %s: %v", f, err)
		}
		text := string(data)
		for _, tok := range forbidden {
			if strings.Contains(text, tok) {
				t.Errorf("ADR-0007 violation: production file %s contains provider literal %s", f, tok)
			}
		}
	}
}
