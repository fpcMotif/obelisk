// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
)

func openTestApp(t *testing.T, fixOpts testutil.FixtureOptions, appOptsFn func(*Options)) (*testutil.SeededFixture, *store.Store, *App, *ui.Tester) {
	t.Helper()

	fix := testutil.SeedFixtureDB(t, fixOpts)
	st, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		t.Fatalf("open fixture store: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })

	opts := Options{
		Store:         st,
		ResolvedPaths: st.Paths(),
		WatchEnabled:  false,
	}
	if appOptsFn != nil {
		appOptsFn(&opts)
	}

	app := NewApp(opts)
	t.Cleanup(app.Close)

	tt := ui.NewTester(app.View, 1280, 820)
	t.Cleanup(tt.Close)

	return fix, st, app, tt
}

func assertCleanReactiveGraph(t *testing.T, tt *ui.Tester) {
	t.Helper()
	if u := tt.Untracked(); len(u) > 0 {
		t.Errorf("untracked signal reads: %v", u)
	}
	if w := tt.OwnedWrites(); len(w) > 0 {
		t.Errorf("owned writes inside view/memo/effect/binding: %v", w)
	}
	if se := tt.StaticEffects(); len(se) > 0 {
		t.Errorf("static effects (first run read no signal): %v", se)
	}
	if dm := tt.DisposedMemos(); len(dm) > 0 {
		t.Errorf("disposed memos still referenced: %v", dm)
	}
	if tt.Animating() || tt.FrameRequested() {
		t.Errorf("view not idle at rest (animating=%v frameRequested=%v)", tt.Animating(), tt.FrameRequested())
	}
}

func TestFirstFrameCatalogueOrderAndIdleInvariants(t *testing.T) {
	_, _, app, tt := openTestApp(t, testutil.FixtureOptions{ExtendedMemorySchema: true}, nil)

	// Default catalogue excludes quiet sessions and orders by COALESCE(ended_at, started_at) DESC.
	got := app.Sessions.Peek()
	wantOrder := []string{
		testutil.SessionClaudeID,
		testutil.SessionCodexID,
		testutil.SessionKimiID,
		testutil.SessionPiID,
	}
	if len(got) != len(wantOrder) {
		t.Fatalf("got %d sessions, want %d: %+v", len(got), len(wantOrder), got)
	}
	for i, wantID := range wantOrder {
		if got[i].ID != wantID {
			t.Errorf("session[%d] = %q, want %q", i, got[i].ID, wantID)
		}
	}

	for _, title := range []string{
		"Implement WAL read-only viewer",
		"Port session-detail seam to Go",
		"Synthesizer DSP experiments",
		"Branch compaction verification",
		"read-only WAL",
	} {
		if !tt.HasText(title) {
			t.Errorf("first frame missing %q; texts=%q", title, tt.Texts())
		}
	}
	if tt.HasText("(Untitled session)") {
		t.Errorf("quiet session should be hidden by default")
	}

	// Flip sort order to Oldest first.
	if err := tt.Click("Sort order"); err != nil {
		t.Fatalf("click Sort order: %v", err)
	}
	if !app.SortAscending.Peek() {
		t.Fatalf("expected SortAscending=true")
	}
	asc := app.Sessions.Peek()
	if len(asc) != 4 || asc[0].ID != testutil.SessionPiID || asc[3].ID != testutil.SessionClaudeID {
		t.Errorf("ascending order mismatch: got %+v", asc)
	}

	// Include quiet sessions.
	if err := tt.Click("Include quiet sessions"); err != nil {
		t.Fatalf("click Include quiet sessions: %v", err)
	}
	if !app.IncludeQuiet.Peek() {
		t.Fatalf("expected IncludeQuiet=true")
	}
	if len(app.Sessions.Peek()) != 5 || !tt.HasText("(Untitled session)") {
		t.Errorf("expected 5 sessions including quiet session; count=%d", len(app.Sessions.Peek()))
	}

	assertCleanReactiveGraph(t, tt)
}

func TestSearchMessagesFTSAndClear(t *testing.T) {
	_, _, app, tt := openTestApp(t, testutil.FixtureOptions{}, nil)

	if err := tt.Focus("Search sessions"); err != nil {
		t.Fatalf("focus search field: %v", err)
	}
	tt.Type("biquad")

	sessions := app.Sessions.Peek()
	if len(sessions) != 1 || sessions[0].ID != testutil.SessionKimiID {
		t.Fatalf("FTS search 'biquad' returned %+v, want only %s", sessions, testutil.SessionKimiID)
	}
	if !strings.Contains(strings.ToLower(sessions[0].MatchSnippet), "biquad") {
		t.Errorf("expected FTS match snippet containing 'biquad', got %q", sessions[0].MatchSnippet)
	}
	if !tt.HasText("biquad") {
		t.Errorf("expected match snippet visible in UI, texts=%q", tt.Texts())
	}

	// Clearing with Escape restores full catalogue.
	tt.Key(0, ui.KeyEscape)
	if app.SearchQuery.Peek() != "" {
		t.Fatalf("expected SearchQuery cleared after Escape, got %q", app.SearchQuery.Peek())
	}
	if got := len(app.Sessions.Peek()); got != 4 {
		t.Errorf("expected 4 sessions after clearing search, got %d", got)
	}

	// Hyphenated token FTS query fallback.
	tt.Type("writer-lease")
	sessions = app.Sessions.Peek()
	if len(sessions) != 1 || sessions[0].ID != testutil.SessionCodexID {
		t.Fatalf("FTS search 'writer-lease' returned %+v, want only %s", sessions, testutil.SessionCodexID)
	}

	tt.Key(0, ui.KeyEscape)
	assertCleanReactiveGraph(t, tt)
}

func TestSourceAndProjectFilters(t *testing.T) {
	_, _, app, tt := openTestApp(t, testutil.FixtureOptions{}, nil)

	// Filter by Source = codex.
	if err := tt.Click("Source filter"); err != nil {
		t.Fatalf("open Source filter: %v", err)
	}
	if err := tt.Click("codex"); err != nil {
		t.Fatalf("select codex: %v", err)
	}
	if app.SourceFilter.Peek() != "codex" {
		t.Fatalf("SourceFilter = %q, want codex", app.SourceFilter.Peek())
	}
	if got := app.Sessions.Peek(); len(got) != 1 || got[0].ID != testutil.SessionCodexID {
		t.Fatalf("codex filter returned %+v", got)
	}

	// Reset source to all.
	if err := tt.Click("Source filter"); err != nil {
		t.Fatalf("reopen Source filter: %v", err)
	}
	if err := tt.Click("All sources"); err != nil {
		t.Fatalf("select All sources: %v", err)
	}
	if len(app.Sessions.Peek()) != 4 {
		t.Fatalf("reset source filter expected 4 sessions, got %d", len(app.Sessions.Peek()))
	}

	// Filter by Project = synth-lab.
	if err := tt.Click("Project filter"); err != nil {
		t.Fatalf("open Project filter: %v", err)
	}
	if err := tt.Click("synth-lab"); err != nil {
		t.Fatalf("select synth-lab: %v", err)
	}
	got := app.Sessions.Peek()
	if len(got) != 2 || got[0].ID != testutil.SessionKimiID || got[1].ID != testutil.SessionPiID {
		t.Fatalf("synth-lab project filter returned %+v", got)
	}

	assertCleanReactiveGraph(t, tt)
}

func TestSessionDetailTimelineDiffsTerminalWorkflowAndSubagentDrilldown(t *testing.T) {
	// Use a tall viewport so all messages of the fixture session are mounted inside the virtualized list.
	fix := testutil.SeedFixtureDB(t, testutil.FixtureOptions{})
	st, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		t.Fatalf("open fixture store: %v", err)
	}
	t.Cleanup(func() { _ = st.Close() })

	app := NewApp(Options{Store: st, ResolvedPaths: st.Paths()})
	t.Cleanup(app.Close)

	tt := ui.NewTester(app.View, 1400, 2200)
	t.Cleanup(tt.Close)

	// SessionClaudeID is selected by default on first frame.
	if app.SelectedSessionID.Peek() != testutil.SessionClaudeID {
		t.Fatalf("selected session = %q, want %q", app.SelectedSessionID.Peek(), testutil.SessionClaudeID)
	}

	// Visible messages, visible summary, diff hunks, terminal output, and workflow agents must appear.
	for _, want := range []string{
		"Please inspect the WAL reader and fix FTS5 snippet quoting.",
		"I will review the database opener and patch the diff formatter.",
		"Implemented read-only WAL store and tests.",
		`mode := "rw"`,
		`mode := "ro"`,
		`queryOnly := true`,
		"$ go test ./store/...",
		"PASS",
		"$ go test -race ./bad",
		"ERROR",
		"Exit code 1",
		"verify-suite",
		"Build package",
		"Run race detector",
	} {
		if !tt.HasText(want) {
			t.Errorf("session detail missing %q", want)
		}
	}

	// Hidden and inactive messages and inactive summaries must NEVER appear (ADR 0007).
	for _, forbidden := range []string{
		"inactive_sentinel_xyz",
		"hidden_sentinel_xyz",
		"Old superseded summary.",
	} {
		if tt.HasText(forbidden) {
			t.Errorf("session detail leaked hidden/inactive content %q", forbidden)
		}
	}

	// Thinking is collapsed by default, and toggles cleanly via the header control.
	if tt.HasText("Check WAL mode=ro semantics before editing.") {
		t.Errorf("thinking should be collapsed by default")
	}
	if err := tt.Click("Toggle thinking"); err != nil {
		t.Fatalf("click Toggle thinking: %v", err)
	}
	if !tt.HasText("Check WAL mode=ro semantics before editing.") {
		t.Errorf("thinking did not appear after toggling Show Thinking")
	}
	if err := tt.Click("Toggle thinking"); err != nil {
		t.Fatalf("click Toggle thinking off: %v", err)
	}

	// Skill instructions disclosure expands markdown on click.
	if tt.HasText("Verify ADR 0007 conformance.") {
		t.Errorf("skill instructions should be collapsed initially")
	}
	if err := tt.Click("Skill instructions"); err != nil {
		t.Fatalf("click skill disclosure: %v", err)
	}
	if !tt.HasText("Verify ADR 0007 conformance.") {
		t.Errorf("skill instructions body did not expand")
	}

	// Drill down into subagent via the inline tool call card button.
	if err := tt.Click("Inspect subagent " + testutil.SubagentPrimaryID); err != nil {
		t.Fatalf("click inline subagent button: %v", err)
	}
	if app.ActiveSubagentID.Peek() != testutil.SubagentPrimaryID {
		t.Fatalf("ActiveSubagentID = %q, want %q", app.ActiveSubagentID.Peek(), testutil.SubagentPrimaryID)
	}
	for _, want := range []string{
		"Back to Session",
		testutil.SubagentPrimaryID,
		"Audit FTS5 queries",
		"Inspect messages_fts triggers.",
		"All three FTS5 triggers are healthy.",
	} {
		if !tt.HasText(want) {
			t.Errorf("subagent detail missing %q; texts=%q", want, tt.Texts())
		}
	}
	if tt.HasText("subagent_hidden_sentinel") {
		t.Errorf("subagent detail leaked hidden message")
	}

	// Navigate back to parent session.
	if err := tt.Click("Back to Session"); err != nil {
		t.Fatalf("click Back to Session: %v", err)
	}
	if app.ActiveSubagentID.Peek() != "" {
		t.Errorf("expected ActiveSubagentID cleared, got %q", app.ActiveSubagentID.Peek())
	}
	if !tt.HasText("Please inspect the WAL reader and fix FTS5 snippet quoting.") {
		t.Errorf("parent session timeline not restored after Back to Session")
	}

	// Also verify drilling into subagent via the header Subagents strip button and returning.
	if err := tt.Click("Open subagent " + testutil.SubagentPrimaryID); err != nil {
		t.Fatalf("click header subagent strip button: %v", err)
	}
	if app.ActiveSubagentID.Peek() != testutil.SubagentPrimaryID {
		t.Fatalf("ActiveSubagentID via strip = %q, want %q", app.ActiveSubagentID.Peek(), testutil.SubagentPrimaryID)
	}
	if err := tt.Click("Back to Session"); err != nil {
		t.Fatalf("click Back to Session second time: %v", err)
	}

	// Select Pi session in the table to verify provider-agnostic diff & inactive exclusion.
	if err := tt.Click("Branch compaction verification"); err != nil {
		t.Fatalf("select Pi session: %v", err)
	}
	if app.SelectedSessionID.Peek() != testutil.SessionPiID {
		t.Fatalf("SelectedSessionID = %q, want %q", app.SelectedSessionID.Peek(), testutil.SessionPiID)
	}
	if !tt.HasText("const gain = 0.75") {
		t.Errorf("expected Pi edit diff added line visible")
	}
	if tt.HasText("pi_inactive_sentinel") {
		t.Errorf("Pi session leaked inactive superseded branch message")
	}

	assertCleanReactiveGraph(t, tt)
}

func TestMemoriesActiveArchivedSyncFieldsAndProvenanceJump(t *testing.T) {
	_, _, app, tt := openTestApp(t, testutil.FixtureOptions{ExtendedMemorySchema: true}, nil)

	// Switch to Memories via sidebar.
	if err := tt.Click("Memories"); err != nil {
		t.Fatalf("click Memories sidebar item: %v", err)
	}
	if app.ActiveTab.Peek() != TabMemories {
		t.Fatalf("ActiveTab = %q, want %q", app.ActiveTab.Peek(), TabMemories)
	}

	// Active filter shows active memories (3 in extended fixture) and hides archived tombstone.
	if got := len(app.Memories.Peek()); got != 3 {
		t.Fatalf("active memories count = %d, want 3", got)
	}
	if tt.HasText("Legacy parser note archived after ADR 0007") {
		t.Errorf("archived memory should not appear under Active filter")
	}

	// Select file-backed active memory and verify sync-ready fields & markdown body.
	if err := tt.Click("WAL read-only concurrency guidelines for Obelisk Go clients"); err != nil {
		t.Fatalf("click active memory: %v", err)
	}
	for _, want := range []string{
		testutil.MemoryActiveID,
		"Active (not deleted)",
		"file",
		"WAL Architecture",
		"Always open obelisk.sqlite with mode=ro and query_only(1).",
	} {
		if !tt.HasText(want) {
			t.Errorf("active memory detail missing %q", want)
		}
	}

	// Switch segmented filter to Archived.
	if err := tt.Click("Archived"); err != nil {
		t.Fatalf("click Archived segment: %v", err)
	}
	if app.MemoryStatus.Peek() != store.MemoryStatusArchived {
		t.Fatalf("MemoryStatus = %q, want %q", app.MemoryStatus.Peek(), store.MemoryStatusArchived)
	}
	if got := app.Memories.Peek(); len(got) != 1 || got[0].ID != testutil.MemoryArchivedID {
		t.Fatalf("archived memories = %+v, want only %s", got, testutil.MemoryArchivedID)
	}
	for _, want := range []string{
		testutil.MemoryArchivedID,
		"ARCHIVED",
		"Superseded by ADR 0007",
		"2026-11-10 10:20:00 UTC",
	} {
		if !tt.HasText(want) {
			t.Errorf("archived memory detail missing %q; texts=%q", want, tt.Texts())
		}
	}

	// Jump via provenance link straight to the archived memory's source session (SessionCodexID).
	if err := tt.Click("Open Source Session"); err != nil {
		t.Fatalf("click Open Source Session: %v", err)
	}
	if app.ActiveTab.Peek() != TabSessions {
		t.Fatalf("ActiveTab after provenance jump = %q, want %q", app.ActiveTab.Peek(), TabSessions)
	}
	if app.SelectedSessionID.Peek() != testutil.SessionCodexID {
		t.Fatalf("SelectedSessionID after provenance jump = %q, want %q", app.SelectedSessionID.Peek(), testutil.SessionCodexID)
	}
	if !tt.HasText("Port session-detail seam to Go") {
		t.Errorf("source session title not shown after provenance jump")
	}

	assertCleanReactiveGraph(t, tt)
}

func TestSettingsDiagnosticsNeverIndexRevealAndAsyncBuild(t *testing.T) {
	var revealedMu sync.Mutex
	var revealedPaths []string

	buildGate := make(chan struct{})
	buildStarted := make(chan store.BuildOptions, 1)

	fix, _, app, tt := openTestApp(t, testutil.FixtureOptions{}, func(opts *Options) {
		opts.RevealPath = func(path string) error {
			revealedMu.Lock()
			revealedPaths = append(revealedPaths, path)
			revealedMu.Unlock()
			return nil
		}
		opts.TriggerBuild = func(ctx context.Context, buildOpts store.BuildOptions) (store.BuildResult, error) {
			buildStarted <- buildOpts
			select {
			case <-buildGate:
			case <-ctx.Done():
				return store.BuildResult{ExitCode: -1}, ctx.Err()
			}
			return store.BuildResult{
				Command:  "obelisk",
				Args:     []string{"--build"},
				Stdout:   "Indexed 4 sessions cleanly",
				ExitCode: 0,
				Duration: 42 * time.Millisecond,
			}, nil
		}
	})

	if err := tt.Click("Settings"); err != nil {
		t.Fatalf("click Settings: %v", err)
	}
	if app.ActiveTab.Peek() != TabSettings {
		t.Fatalf("ActiveTab = %q, want %q", app.ActiveTab.Peek(), TabSettings)
	}

	for _, want := range []string{
		fix.DBPath,
		"github.com/liustack/sqlite v0.10.0",
		"Missing",
	} {
		if !tt.HasText(want) {
			t.Errorf("settings view missing %q", want)
		}
	}

	// Toggle .metadata_never_index on disk -> Created ("Protected").
	markerPath := filepath.Join(fix.Dir, ".metadata_never_index")
	if err := tt.Click("Toggle metadata never index"); err != nil {
		t.Fatalf("create .metadata_never_index: %v", err)
	}
	if _, err := os.Stat(markerPath); err != nil {
		t.Fatalf("expected %s to exist on disk: %v", markerPath, err)
	}
	if !tt.HasText("Protected") {
		t.Errorf("expected Protected badge after creating .metadata_never_index")
	}

	// Toggle .metadata_never_index again -> Removed ("Missing").
	if err := tt.Click("Toggle metadata never index"); err != nil {
		t.Fatalf("remove .metadata_never_index: %v", err)
	}
	if _, err := os.Stat(markerPath); !os.IsNotExist(err) {
		t.Fatalf("expected %s removed from disk, got err=%v", markerPath, err)
	}
	if !tt.HasText("Missing") {
		t.Errorf("expected Missing badge after removing .metadata_never_index")
	}

	// Click Reveal Database Path and assert mock invoked with DBPath.
	if err := tt.Click("Reveal Database Path"); err != nil {
		t.Fatalf("click Reveal Database Path: %v", err)
	}
	revealedMu.Lock()
	gotRevealed := append([]string(nil), revealedPaths...)
	revealedMu.Unlock()
	if len(gotRevealed) != 1 || gotRevealed[0] != fix.DBPath {
		t.Fatalf("RevealPath calls = %q, want [%q]", gotRevealed, fix.DBPath)
	}

	// Click Run obelisk --build and verify async execution posts results back via c.Post.
	if err := tt.Click("Run obelisk --build"); err != nil {
		t.Fatalf("click Run obelisk --build: %v", err)
	}
	select {
	case <-buildStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for async TriggerBuild goroutine to start")
	}
	if !app.BuildRunning.Peek() {
		t.Errorf("expected BuildRunning=true while build is in flight")
	}
	close(buildGate)

	deadline := time.Now().Add(2 * time.Second)
	for !tt.FrameRequested() && time.Now().Before(deadline) {
		runtime.Gosched()
		time.Sleep(time.Millisecond)
	}
	tt.Frame()

	if app.BuildRunning.Peek() {
		t.Errorf("expected BuildRunning=false after c.Post completion")
	}
	if !tt.HasText("Build succeeded (exit 0") {
		t.Errorf("expected build success status, got %q", app.BuildStatus.Peek())
	}
	if !tt.HasText("Indexed 4 sessions cleanly") {
		t.Errorf("expected build stdout rendered, got %q", app.BuildOutput.Peek())
	}

	assertCleanReactiveGraph(t, tt)
}

func TestLiveWALRefreshUpdatesUIWithoutResettingState(t *testing.T) {
	fix, _, app, tt := openTestApp(t, testutil.FixtureOptions{KeepWriterOpen: true}, func(opts *Options) {
		opts.WatchEnabled = true
		opts.WatchInterval = 25 * time.Millisecond
		opts.WatchDebounce = -1
	})

	// Switch to Memories tab first to ensure WAL refresh preserves unrelated UI navigation state,
	// then also verify Sessions count & catalogue update cleanly.
	if err := tt.Click("Memories"); err != nil {
		t.Fatalf("click Memories: %v", err)
	}

	// Commit a brand-new session through the writer handle (live WAL write).
	const liveSessionID = "sess-live-wal-009"
	const liveTitle = "Live WAL session streamed in"
	if _, err := fix.WriterDB.Exec(`
		INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source)
		VALUES (?, ?, 'obelisk', '/workspace/obelisk', '2026-11-11T10:00:00.000Z', '2026-11-11T10:05:00.000Z', 'live/wal', '1.0.0', 1, '/logs/live.jsonl', 'claude')`,
		liveSessionID, liveTitle,
	); err != nil {
		t.Fatalf("insert live session: %v", err)
	}

	// Wait for store.Watch to detect the WAL commit and post to the UI thread via c.Post.
	deadline := time.Now().Add(3 * time.Second)
	for !tt.FrameRequested() && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	tt.Frame()

	if app.LiveRefreshCount.Peek() < 1 {
		t.Fatalf("expected LiveRefreshCount >= 1 after WAL commit, got %d", app.LiveRefreshCount.Peek())
	}
	if app.ActiveTab.Peek() != TabMemories {
		t.Errorf("WAL refresh unexpectedly reset ActiveTab to %q", app.ActiveTab.Peek())
	}
	if app.TotalSessions.Peek() != 5 {
		t.Errorf("TotalSessions = %d after live WAL insert, want 5", app.TotalSessions.Peek())
	}

	// Switch back to Sessions and confirm the newly indexed session is visible at the top.
	if err := tt.Click("Sessions"); err != nil {
		t.Fatalf("click Sessions: %v", err)
	}
	if !tt.HasText(liveTitle) {
		t.Errorf("expected live WAL session %q visible in catalogue", liveTitle)
	}

	assertCleanReactiveGraph(t, tt)
}

func TestMissingDatabaseOnboardingState(t *testing.T) {
	dir := t.TempDir()
	paths := store.ObeliskPaths{
		Layout:                 store.LayoutCustom,
		ConfigDir:              dir,
		DataDir:                dir,
		DBPath:                 filepath.Join(dir, "obelisk.sqlite"),
		MetadataNeverIndexPath: filepath.Join(dir, ".metadata_never_index"),
	}
	app := NewApp(Options{
		Store:         nil,
		ResolvedPaths: paths,
		DBMissingErr:  "obelisk database not found",
	})
	t.Cleanup(app.Close)

	tt := ui.NewTester(app.View, 1280, 820)
	t.Cleanup(tt.Close)

	if !tt.HasText("Sessions unavailable") || !tt.HasText(paths.DBPath) {
		t.Errorf("missing DB onboarding not shown; texts=%q", tt.Texts())
	}
	if err := tt.Click("Open Settings"); err != nil {
		t.Fatalf("click Open Settings: %v", err)
	}
	if app.ActiveTab.Peek() != TabSettings {
		t.Fatalf("ActiveTab = %q, want %q", app.ActiveTab.Peek(), TabSettings)
	}

	assertCleanReactiveGraph(t, tt)
}

func BenchmarkFirstFrame(b *testing.B) {
	fix := testutil.SeedFixtureDB(b, testutil.FixtureOptions{
		ExtendedMemorySchema: true,
		CheckpointAndClose:   true,
	})
	st, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		b.Fatalf("open fixture store: %v", err)
	}
	defer func() { _ = st.Close() }()

	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		app := NewApp(Options{
			Store:         st,
			ResolvedPaths: st.Paths(),
			WatchEnabled:  false,
		})
		tt := ui.NewTester(app.View, 1280, 820)
		tt.Close()
		app.Close()
	}
}
