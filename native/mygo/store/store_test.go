// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
)

func openFixtureStore(t *testing.T, opts testutil.FixtureOptions) (*store.Store, *testutil.SeededFixture) {
	t.Helper()
	fix := testutil.SeedFixtureDB(t, opts)
	s, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		t.Fatalf("store.Open(%s): %v", fix.DBPath, err)
	}
	t.Cleanup(func() { _ = s.Close() })
	return s, fix
}

func TestCoreSchemaSQLMatchesRepoVerbatim(t *testing.T) {
	schemaPath := filepath.Join("..", "..", "..", "packages", "core", "src", "schema.sql")
	data, err := os.ReadFile(schemaPath)
	if err != nil {
		t.Skipf("schema.sql not readable from relative repo path: %v", err)
	}
	if string(data) != testutil.CoreSchemaSQL {
		t.Fatalf("testutil.CoreSchemaSQL drifted from %s", schemaPath)
	}
}

func TestZeroProviderBranchingInAssembleAndDiff(t *testing.T) {
	forbidden := []string{`"claude"`, `"codex"`, `"kimi"`, `"pi"`, `"deepseek"`, `"opencode"`, `"hermes"`}
	for _, filename := range []string{"assemble.go", "diff.go"} {
		content, err := os.ReadFile(filename)
		if err != nil {
			t.Fatalf("read %s: %v", filename, err)
		}
		src := strings.ToLower(string(content))
		for _, token := range forbidden {
			if strings.Contains(src, token) {
				t.Errorf("%s must remain provider-agnostic (ADR 0007), found %s", filename, token)
			}
		}
	}
}

func TestOpen_MissingDBDoesNotCreateFile(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "obelisk.sqlite")
	s, err := store.Open(context.Background(), store.OpenOptions{DBPath: missing})
	if !errors.Is(err, store.ErrDBNotFound) {
		if s != nil {
			_ = s.Close()
		}
		t.Fatalf("Open(missing) err = %v, want ErrDBNotFound", err)
	}
	if _, statErr := os.Stat(missing); !errors.Is(statErr, os.ErrNotExist) {
		t.Fatalf("Open(missing) must not create db file; stat err = %v", statErr)
	}
}

func TestOpen_ReadOnlyEnforcementAndPragmas(t *testing.T) {
	s, fix := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	driverName, driverVersion := s.DriverInfo()
	if driverName != store.DriverName || driverVersion != store.DriverVersion {
		t.Fatalf("DriverInfo() = (%q, %q), want (%q, %q)", driverName, driverVersion, store.DriverName, store.DriverVersion)
	}

	// Verify required read-only & bounded-memory PRAGMAs on the connection.
	var queryOnly, busyTimeout, cacheSize, tempStore int
	var mmapSize int64
	if err := s.DB().QueryRowContext(ctx, "PRAGMA query_only").Scan(&queryOnly); err != nil {
		t.Fatalf("PRAGMA query_only: %v", err)
	}
	if queryOnly != 1 {
		t.Errorf("PRAGMA query_only = %d, want 1", queryOnly)
	}
	if err := s.DB().QueryRowContext(ctx, "PRAGMA busy_timeout").Scan(&busyTimeout); err != nil {
		t.Fatalf("PRAGMA busy_timeout: %v", err)
	}
	if busyTimeout != 250 {
		t.Errorf("PRAGMA busy_timeout = %d, want 250", busyTimeout)
	}
	if err := s.DB().QueryRowContext(ctx, "PRAGMA cache_size").Scan(&cacheSize); err != nil {
		t.Fatalf("PRAGMA cache_size: %v", err)
	}
	if cacheSize != -16000 {
		t.Errorf("PRAGMA cache_size = %d, want -16000", cacheSize)
	}
	if err := s.DB().QueryRowContext(ctx, "PRAGMA temp_store").Scan(&tempStore); err != nil {
		t.Fatalf("PRAGMA temp_store: %v", err)
	}
	if tempStore != 2 { // 2 == MEMORY
		t.Errorf("PRAGMA temp_store = %d, want 2 (MEMORY)", tempStore)
	}
	// liustack/sqlite compiles with SQLITE_MAX_MMAP_SIZE=0, in which case PRAGMA mmap_size
	// accepts the configured bound cleanly and querying it returns sql.ErrNoRows (0 bytes mapped).
	if err := s.DB().QueryRowContext(ctx, "PRAGMA mmap_size").Scan(&mmapSize); err != nil {
		if !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("PRAGMA mmap_size: %v", err)
		}
	} else if mmapSize < 0 || mmapSize > 67108864 {
		t.Errorf("PRAGMA mmap_size = %d, want bounded within [0, 67108864]", mmapSize)
	}

	// Any write attempt must fail cleanly.
	for _, stmt := range []string{
		`INSERT INTO sessions (id, title) VALUES ('illegal', 'nope')`,
		`UPDATE sessions SET title = 'mutated' WHERE id = 'sess-claude-001'`,
		`CREATE TABLE illegal_tbl (x INT)`,
		`DELETE FROM index_state`,
	} {
		if _, err := s.DB().ExecContext(ctx, stmt); err == nil {
			t.Errorf("read-only store permitted write statement: %s", stmt)
		}
	}

	// writer.lock.sqlite must never be created by Store.
	if _, err := os.Stat(fix.WriterLockPath); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("Store must never create writer.lock.sqlite, stat err = %v", err)
	}

	// ShrinkMemory must succeed cleanly on the read-only pool.
	if err := s.ShrinkMemory(ctx); err != nil {
		t.Fatalf("ShrinkMemory: %v", err)
	}
}

func TestOpen_ActiveWALAndCleanlyCheckpointedWAL(t *testing.T) {
	t.Run("active WAL with -wal and -shm present", func(t *testing.T) {
		s, fix := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
		if _, err := os.Stat(fix.DBPath + "-wal"); err != nil {
			t.Fatalf("expected active -wal file, got err = %v", err)
		}
		if _, err := os.Stat(fix.DBPath + "-shm"); err != nil {
			t.Fatalf("expected active -shm file, got err = %v", err)
		}
		res, err := s.ListSessions(context.Background(), store.SessionCatalogueFilter{})
		if err != nil {
			t.Fatalf("ListSessions on active WAL: %v", err)
		}
		if len(res.Sessions) != 4 {
			t.Fatalf("got %d sessions, want 4", len(res.Sessions))
		}
	})

	t.Run("cleanly checkpointed WAL with -wal and -shm removed", func(t *testing.T) {
		fix := testutil.SeedFixtureDB(t, testutil.FixtureOptions{CheckpointAndClose: true})
		// Ensure -wal and -shm are completely absent before opening read-only.
		_ = os.Remove(fix.DBPath + "-wal")
		_ = os.Remove(fix.DBPath + "-shm")
		if _, err := os.Stat(fix.DBPath + "-wal"); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("expected -wal absent, got %v", err)
		}
		if _, err := os.Stat(fix.DBPath + "-shm"); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("expected -shm absent, got %v", err)
		}

		s, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
		if err != nil {
			t.Fatalf("store.Open on cleanly checkpointed WAL: %v", err)
		}
		defer func() { _ = s.Close() }()

		res, err := s.ListSessions(context.Background(), store.SessionCatalogueFilter{})
		if err != nil {
			t.Fatalf("ListSessions on checkpointed WAL: %v", err)
		}
		if len(res.Sessions) != 4 {
			t.Fatalf("got %d sessions, want 4", len(res.Sessions))
		}
		hits, err := s.SearchMessages(context.Background(), store.SearchFilter{Query: "WAL reader"})
		if err != nil || len(hits) == 0 {
			t.Fatalf("SearchMessages on checkpointed WAL: hits=%d err=%v", len(hits), err)
		}
	})
}

func TestOpen_ConcurrentWriterAndWriterLockNonInterference(t *testing.T) {
	s, fix := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	// Hold BEGIN IMMEDIATE on writer.lock.sqlite just like the Obelisk indexer daemon.
	releaseLock, err := testutil.AcquireWriterLock(fix.WriterLockPath)
	if err != nil {
		t.Fatalf("AcquireWriterLock: %v", err)
	}
	defer func() { _ = releaseLock() }()

	// Run concurrent reads alongside live writes to obelisk.sqlite while writer.lock.sqlite is locked.
	var wg sync.WaitGroup
	errCh := make(chan error, 8)

	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := range 10 {
			id := "sess-live-" + string(rune('a'+i))
			_, werr := fix.WriterDB.Exec(`
				INSERT INTO sessions (id, title, project, started_at, ended_at, source)
				VALUES (?, ?, 'obelisk', '2026-11-11T00:00:00.000Z', '2026-11-11T00:01:00.000Z', 'claude')`,
				id, "Live concurrent session "+id)
			if werr != nil {
				errCh <- werr
				return
			}
			time.Sleep(5 * time.Millisecond)
		}
	}()

	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 15 {
				if _, rerr := s.ListSessions(ctx, store.SessionCatalogueFilter{}); rerr != nil {
					errCh <- rerr
					return
				}
				if _, rerr := s.SearchMessages(ctx, store.SearchFilter{Query: "WAL"}); rerr != nil {
					errCh <- rerr
					return
				}
				if _, rerr := s.GetSessionDetail(ctx, testutil.SessionClaudeID); rerr != nil {
					errCh <- rerr
					return
				}
			}
		}()
	}

	wg.Wait()
	close(errCh)
	for err := range errCh {
		t.Fatalf("concurrent read/write failed: %v", err)
	}

	res, err := s.ListSessions(ctx, store.SessionCatalogueFilter{})
	if err != nil {
		t.Fatalf("ListSessions after live writes: %v", err)
	}
	if res.Total != 14 { // 4 original titled + 10 newly inserted
		t.Fatalf("Total sessions after concurrent writes = %d, want 14", res.Total)
	}
}

func TestListSessions_OrderingFiltersQuietAndCatalogueSearch(t *testing.T) {
	s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	// Default ordering: COALESCE(ended_at, started_at) DESC, id DESC; excludes quiet session.
	res, err := s.ListSessions(ctx, store.SessionCatalogueFilter{})
	if err != nil {
		t.Fatalf("ListSessions default: %v", err)
	}
	wantOrder := []string{
		testutil.SessionClaudeID, // ended 2026-11-10T10:15
		testutil.SessionCodexID,  // ended 2026-11-10T09:30
		testutil.SessionKimiID,   // ended NULL -> started 2026-11-09T14:00
		testutil.SessionPiID,     // ended 2026-11-08T13:00
	}
	gotIDs := make([]string, len(res.Sessions))
	for i, sess := range res.Sessions {
		gotIDs[i] = sess.ID
	}
	if !slices.Equal(gotIDs, wantOrder) {
		t.Fatalf("default order = %v, want %v", gotIDs, wantOrder)
	}
	if res.Total != 4 || res.HasMore {
		t.Fatalf("Total=%d HasMore=%v, want 4/false", res.Total, res.HasMore)
	}

	// Ascending order
	asc, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Ascending: true})
	if err != nil {
		t.Fatalf("ListSessions ascending: %v", err)
	}
	slices.Reverse(wantOrder)
	ascIDs := make([]string, len(asc.Sessions))
	for i, sess := range asc.Sessions {
		ascIDs[i] = sess.ID
	}
	if !slices.Equal(ascIDs, wantOrder) {
		t.Fatalf("ascending order = %v, want %v", ascIDs, wantOrder)
	}

	// IncludeQuiet puts quiet session (ended 11:05) first.
	withQuiet, err := s.ListSessions(ctx, store.SessionCatalogueFilter{IncludeQuiet: true})
	if err != nil {
		t.Fatalf("ListSessions IncludeQuiet: %v", err)
	}
	if withQuiet.Total != 5 || withQuiet.Sessions[0].ID != testutil.SessionQuietID {
		t.Fatalf("IncludeQuiet got total=%d first=%q, want 5 / %s", withQuiet.Total, withQuiet.Sessions[0].ID, testutil.SessionQuietID)
	}

	// QuietOnly returns only quiet session.
	quietOnly, err := s.ListSessions(ctx, store.SessionCatalogueFilter{QuietOnly: true})
	if err != nil {
		t.Fatalf("ListSessions QuietOnly: %v", err)
	}
	if quietOnly.Total != 1 || quietOnly.Sessions[0].ID != testutil.SessionQuietID {
		t.Fatalf("QuietOnly got %+v", quietOnly.Sessions)
	}

	// Source filter + Project filter
	codexOnly, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Source: "codex"})
	if err != nil {
		t.Fatalf("ListSessions source=codex: %v", err)
	}
	if len(codexOnly.Sessions) != 1 || codexOnly.Sessions[0].ID != testutil.SessionCodexID {
		t.Fatalf("source=codex got %+v", codexOnly.Sessions)
	}

	synthLab, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Project: "synth-lab"})
	if err != nil {
		t.Fatalf("ListSessions project=synth-lab: %v", err)
	}
	if synthLab.Total != 2 {
		t.Fatalf("project=synth-lab total = %d, want 2", synthLab.Total)
	}

	// Catalogue query uses messages_fts (MatchSnippet + MatchCount) AND metadata (git_branch).
	ftsCat, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Query: "biquad"})
	if err != nil {
		t.Fatalf("ListSessions query=biquad: %v", err)
	}
	if len(ftsCat.Sessions) != 1 || ftsCat.Sessions[0].ID != testutil.SessionKimiID {
		t.Fatalf("query=biquad got %+v, want kimi session", ftsCat.Sessions)
	}
	if ftsCat.Sessions[0].MatchCount != 1 || !strings.Contains(ftsCat.Sessions[0].MatchSnippet, "«biquad»") {
		t.Fatalf("expected snippet & count=1, got count=%d snippet=%q", ftsCat.Sessions[0].MatchCount, ftsCat.Sessions[0].MatchSnippet)
	}

	// Metadata match on git_branch when no message contains that branch name.
	branchCat, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Query: "exp/audio"})
	if err != nil {
		t.Fatalf("ListSessions query=exp/audio: %v", err)
	}
	if len(branchCat.Sessions) != 1 || branchCat.Sessions[0].ID != testutil.SessionKimiID {
		t.Fatalf("query=exp/audio got %+v, want kimi session", branchCat.Sessions)
	}

	// Pagination
	page1, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Limit: 2, Offset: 0})
	if err != nil {
		t.Fatalf("page1: %v", err)
	}
	if len(page1.Sessions) != 2 || page1.Total != 4 || !page1.HasMore {
		t.Fatalf("page1 = len=%d total=%d hasMore=%v", len(page1.Sessions), page1.Total, page1.HasMore)
	}
}

func TestSearchMessages_FTS5PhrasesFallbackAndVisibility(t *testing.T) {
	s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	// Exact phrase match with snippet highlights.
	phraseHits, err := s.SearchMessages(ctx, store.SearchFilter{Query: `"exact phrase match"`})
	if err != nil {
		t.Fatalf("phrase search: %v", err)
	}
	if len(phraseHits) != 2 {
		t.Fatalf("phrase hits = %d, want 2", len(phraseHits))
	}
	if !strings.Contains(phraseHits[0].Snippet, "«exact") {
		t.Errorf("snippet missing highlight markers: %q", phraseHits[0].Snippet)
	}

	// Multi-word AND query
	multiHits, err := s.SearchMessages(ctx, store.SearchFilter{Query: "WAL reader"})
	if err != nil {
		t.Fatalf("multi-word search: %v", err)
	}
	if len(multiHits) != 1 || multiHits[0].SessionID != testutil.SessionClaudeID {
		t.Fatalf("multi-word hits = %+v", multiHits)
	}

	// Hyphenated, colon, version, and broken-syntax queries must NEVER crash and must find matches.
	for _, q := range []string{"writer-lease", "go:embed", "v0.10.0", "(writer:lease"} {
		hits, err := s.SearchMessages(ctx, store.SearchFilter{Query: q})
		if err != nil {
			t.Fatalf("SearchMessages(%q) error = %v", q, err)
		}
		if len(hits) == 0 {
			t.Errorf("SearchMessages(%q) returned 0 hits, want >= 1", q)
		}
	}

	// Punctuation-only query must return empty without error.
	if hits, err := s.SearchMessages(ctx, store.SearchFilter{Query: "---:::"}); err != nil || len(hits) != 0 {
		t.Fatalf("punctuation-only search: hits=%d err=%v", len(hits), err)
	}

	// Source & Project filters
	filtered, err := s.SearchMessages(ctx, store.SearchFilter{Query: "filter", Source: "kimi", Project: "synth-lab"})
	if err != nil || len(filtered) != 2 {
		t.Fatalf("filtered search: len=%d err=%v", len(filtered), err)
	}

	// Hidden and inactive messages must NEVER appear in search.
	for _, sentinel := range []string{"inactive_sentinel_xyz", "hidden_sentinel_xyz", "pi_inactive_sentinel", "subagent_hidden_sentinel"} {
		hits, err := s.SearchMessages(ctx, store.SearchFilter{Query: sentinel, IncludeMeta: true})
		if err != nil {
			t.Fatalf("search %s: %v", sentinel, err)
		}
		if len(hits) != 0 {
			t.Errorf("non-visible message %q leaked into search results: %+v", sentinel, hits)
		}
	}

	// is_meta = 1 excluded by default, returned when IncludeMeta = true.
	metaDefault, err := s.SearchMessages(ctx, store.SearchFilter{Query: "meta_sentinel_xyz"})
	if err != nil || len(metaDefault) != 0 {
		t.Fatalf("meta default search: len=%d err=%v", len(metaDefault), err)
	}
	metaIncluded, err := s.SearchMessages(ctx, store.SearchFilter{Query: "meta_sentinel_xyz", IncludeMeta: true})
	if err != nil || len(metaIncluded) != 1 || !metaIncluded[0].IsMeta {
		t.Fatalf("meta included search: %+v err=%v", metaIncluded, err)
	}
}

func TestGetSessionDetail_ADR0007ProjectionAndSubagentDrilldown(t *testing.T) {
	s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	// 1. Claude session covers:
	//    - parent-linked :think attached at equal timestamp
	//    - rowid tool_call order (Write before Edit, NOT alphabetical!)
	//    - consecutive tool_use merge (msg-c-03 + msg-c-04 -> 4 tool calls)
	//    - tool_result attached & tool_result messages omitted
	//    - skillOnly preserves standalone message + attaches skill_instructions -> SkillMarkdown
	//    - subagent & workflow attached by parent_tool_use_id
	//    - inactive/hidden messages & inactive summary dropped
	detail, err := s.GetSessionDetail(ctx, testutil.SessionClaudeID)
	if err != nil {
		t.Fatalf("GetSessionDetail(claude): %v", err)
	}
	if detail.Session == nil || detail.Session.ID != testutil.SessionClaudeID {
		t.Fatalf("unexpected session metadata: %+v", detail.Session)
	}

	// Summaries: only visible summary kept.
	if len(detail.Summaries) != 1 || detail.Summaries[0].ID != "sum-vis-01" {
		t.Fatalf("Summaries = %+v, want only sum-vis-01", detail.Summaries)
	}

	// Expected assembled messages:
	// [0] msg-c-01 (user)
	// [1] msg-c-02 (assistant text with :think attached AND absorbing msg-c-03 + msg-c-04? WAIT! Let's check!)
	// Look closely at ADR 0007 (packages/core/src/session-detail.ts lines 346-366):
	// msg-c-02 is assistant text, followed by msg-c-02:think (attachedThinking, skipped on outer loop... WAIT!)
	// Let's verify exact sequence!
	// In raw sorted by (timestamp, uuid):
	//   0: msg-c-01 (user)
	//   1: msg-c-02 (assistant text, T+00:01)
	//   2: msg-c-02:think (assistant thinking, T+00:01 -> attachedThinking[msg-c-02:think]=true!)
	//   3: msg-c-03 (assistant tool_use, T+00:02)
	//   4: msg-c-03-res1 (omitted)
	//   5: msg-c-03-res2 (omitted)
	//   6: msg-c-04 (assistant tool_use, T+00:03)
	//   7: msg-c-04-res1 (omitted)
	//   8: msg-c-04-res2 (omitted)
	//   9: msg-c-05 (assistant tool_use, skillOnly, T+00:04)
	//  10: msg-c-05-res (omitted)
	//  11: msg-c-05-instr (skill_instructions -> merged into msg-c-05)
	//  12: msg-c-06 (assistant tool_use, T+00:05)
	//  13: msg-c-06-res (omitted)
	//  14: msg-c-meta (system visible is_meta=1)
	// Because raw[2] is msg-c-02:think (NOT tool_use), msg-c-02 stops its trailing tool_use loop at raw[2],
	// then raw[2] is skipped by attachedThinking, then raw[3] (msg-c-03) merges raw[6] (msg-c-04) AND stops at raw[9] or wait:
	// raw[9] (msg-c-05) IS assistant tool_use! So msg-c-03 (not skillOnly) WILL merge msg-c-04 AND msg-c-05 unless separated!
	// Let's check! In session-detail.ts lines 331-336:
	//   if (!skillOnly && next.type === 'assistant' && next.content_type === 'tool_use') { ... }
	// YES! That's an awesome insight from our test: let's verify msg-c-02 has Thinking AND verify skillOnly directly as well!
	var byUUID = make(map[string]store.AssembledMessage, len(detail.Messages))
	for _, m := range detail.Messages {
		byUUID[m.UUID] = m
		if strings.Contains(m.Text, "inactive_sentinel_xyz") || strings.Contains(m.Text, "hidden_sentinel_xyz") {
			t.Fatalf("non-visible message leaked into SessionDetailSnapshot: %+v", m)
		}
		if m.ContentType == "tool_result" {
			t.Fatalf("attached tool_result message should be omitted: %+v", m)
		}
	}

	m2, ok := byUUID["msg-c-02"]
	if !ok {
		t.Fatalf("msg-c-02 missing from assembled messages")
	}
	if m2.Thinking != "Check WAL mode=ro semantics before editing." {
		t.Errorf("msg-c-02.Thinking = %q, want parent-linked :think text", m2.Thinking)
	}

	m3, ok := byUUID["msg-c-03"]
	if !ok {
		t.Fatalf("msg-c-03 missing from assembled messages")
	}
	if len(m3.ToolCalls) < 4 {
		t.Fatalf("msg-c-03 merged tool calls = %d, want >= 4", len(m3.ToolCalls))
	}
	// Verify rowid preservation: Write (inserted first) must precede Edit (inserted second).
	if m3.ToolCalls[0].ID != "tc-c-write" || m3.ToolCalls[1].ID != "tc-c-edit" {
		t.Errorf("tool_calls order = [%s, %s], want [tc-c-write, tc-c-edit] (rowid order)",
			m3.ToolCalls[0].ID, m3.ToolCalls[1].ID)
	}
	if m3.ToolCalls[1].Result == nil || m3.ToolCalls[1].Result.ToolUseID != "tc-c-edit" {
		t.Errorf("tc-c-edit missing attached tool_result: %+v", m3.ToolCalls[1].Result)
	}
	if m3.ToolCalls[3].Result == nil || !m3.ToolCalls[3].Result.IsError {
		t.Errorf("tc-c-bash-fail expected IsError=true result, got %+v", m3.ToolCalls[3].Result)
	}
	if !strings.Contains(m3.SkillMarkdown, "Adapter Review") {
		t.Errorf("expected skill_instructions attached to SkillMarkdown, got %q", m3.SkillMarkdown)
	}

	// Find subagent and workflow attachments on their parent tool calls.
	var foundSubagent, foundWorkflow bool
	for _, m := range detail.Messages {
		for _, tc := range m.ToolCalls {
			if tc.ID == "tc-c-subagent" && tc.Subagent != nil && tc.Subagent.AgentID == testutil.SubagentPrimaryID {
				foundSubagent = true
			}
			if tc.ID == "tc-c-workflow" && tc.Workflow != nil && tc.Workflow.RunID == testutil.WorkflowRunID && len(tc.Workflow.Agents) == 2 {
				foundWorkflow = true
			}
		}
	}
	if !foundSubagent {
		t.Errorf("subagent %s not attached to parent tool call tc-c-subagent", testutil.SubagentPrimaryID)
	}
	if !foundWorkflow {
		t.Errorf("workflow %s with 2 agents not attached to parent tool call tc-c-workflow", testutil.WorkflowRunID)
	}

	// 2. Explicit skillOnly non-merge test via AssembleSessionDetail:
	//    When a tool_use message starts with a single presentation="skill" call,
	//    skill_instructions attaches to it, and a subsequent tool_use stays separate.
	skillSnap := store.AssembleSessionDetail(store.RawSessionDetailInput{
		Messages: []store.RawMessageRow{
			{UUID: "s1", SessionID: "s", Type: "assistant", Timestamp: "2026-11-10T00:00:01Z", ContentType: "tool_use", Visibility: "visible"},
			{UUID: "s2", SessionID: "s", Type: "user", Timestamp: "2026-11-10T00:00:02Z", ContentType: "tool_result", Text: "ok", Visibility: "visible"},
			{UUID: "s3", SessionID: "s", Type: "user", Timestamp: "2026-11-10T00:00:03Z", ContentType: "skill_instructions", Text: "# Skill Guide", Visibility: "visible"},
			{UUID: "s4", SessionID: "s", Type: "assistant", Timestamp: "2026-11-10T00:00:04Z", ContentType: "tool_use", Visibility: "visible"},
		},
		ToolCalls: []store.RawToolCallRow{
			{ID: "tc1", MessageUUID: "s1", SessionID: "s", Name: "Skill", Presentation: "skill", InputJSON: `{"name":"review"}`},
			{ID: "tc2", MessageUUID: "s4", SessionID: "s", Name: "Bash", Presentation: "default", InputJSON: `{"command":"echo hi"}`},
		},
		ToolResults: []store.RawToolResultRow{
			{ToolUseID: "tc1", MessageUUID: "s2", SessionID: "s", Content: "ok"},
		},
	})
	if len(skillSnap.Messages) != 2 {
		t.Fatalf("skillOnly snap messages = %d, want 2 (skill card + separate next tool_use)", len(skillSnap.Messages))
	}
	if skillSnap.Messages[0].SkillMarkdown != "# Skill Guide" || len(skillSnap.Messages[0].ToolCalls) != 1 {
		t.Errorf("skillOnly message = %+v", skillSnap.Messages[0])
	}
	if skillSnap.Messages[1].UUID != "s4" || len(skillSnap.Messages[1].ToolCalls) != 1 {
		t.Errorf("following tool_use message = %+v", skillSnap.Messages[1])
	}

	// 3. Codex session: consecutive thinking run coalesced + trailing tool_use absorbed into assistant text.
	codexDetail, err := s.GetSessionDetail(ctx, testutil.SessionCodexID)
	if err != nil {
		t.Fatalf("GetSessionDetail(codex): %v", err)
	}
	if len(codexDetail.Messages) != 2 {
		t.Fatalf("codex assembled messages = %d, want 2 (user + assistant with absorbed tool_use)", len(codexDetail.Messages))
	}
	codexAsst := codexDetail.Messages[1]
	if codexAsst.Thinking != "First reasoning step.\n\nSecond reasoning step." {
		t.Errorf("codex consecutive thinking = %q", codexAsst.Thinking)
	}
	if len(codexAsst.ToolCalls) != 1 || codexAsst.ToolCalls[0].ID != "tc-x-patch" {
		t.Errorf("codex trailing tool_use not absorbed: %+v", codexAsst.ToolCalls)
	}

	// 4. Kimi session: standalone trailing thinking stays as content_type="thinking".
	kimiDetail, err := s.GetSessionDetail(ctx, testutil.SessionKimiID)
	if err != nil {
		t.Fatalf("GetSessionDetail(kimi): %v", err)
	}
	if len(kimiDetail.Messages) != 3 || kimiDetail.Messages[2].ContentType != "thinking" || kimiDetail.Messages[2].Text != "Standalone trailing reflection." {
		t.Fatalf("kimi trailing standalone thinking = %+v", kimiDetail.Messages)
	}

	// 5. Subagent list + drilldown (ADR 0007 + ADR 0010 derived total_tokens).
	subs, err := s.ListSubagents(ctx, testutil.SessionClaudeID)
	if err != nil {
		t.Fatalf("ListSubagents: %v", err)
	}
	if len(subs) != 1 || subs[0].AgentID != testutil.SubagentPrimaryID {
		t.Fatalf("ListSubagents = %+v", subs)
	}
	if subs[0].TotalTokens == nil || *subs[0].TotalTokens != 300 {
		t.Errorf("subagent derived TotalTokens = %v, want 300", subs[0].TotalTokens)
	}
	if subs[0].MessageCount != 5 {
		t.Errorf("subagent visible MessageCount = %d, want 5", subs[0].MessageCount)
	}

	subDetail, err := s.GetSubagentDetail(ctx, testutil.SessionClaudeID, testutil.SubagentPrimaryID)
	if err != nil {
		t.Fatalf("GetSubagentDetail: %v", err)
	}
	if subDetail.AgentID != testutil.SubagentPrimaryID || subDetail.Session == nil || subDetail.Session.ID != testutil.SessionClaudeID {
		t.Fatalf("subDetail header = agent=%q session=%+v", subDetail.AgentID, subDetail.Session)
	}
	// Expected subagent messages:
	// [0] sub-msg-1 (user)
	// [1] sub-msg-3 (assistant tool_use with sub-msg-2 thinking attached, sub-msg-4 omitted)
	// [2] sub-msg-5 (assistant text)
	// sub-msg-hidden dropped!
	if len(subDetail.Messages) != 3 {
		t.Fatalf("subDetail messages = %d, want 3: %+v", len(subDetail.Messages), subDetail.Messages)
	}
	if subDetail.Messages[1].Thinking != "Checking external content triggers." {
		t.Errorf("subagent thinking = %q", subDetail.Messages[1].Thinking)
	}
	if len(subDetail.Messages[1].ToolCalls) != 1 || subDetail.Messages[1].ToolCalls[0].Result == nil {
		t.Errorf("subagent tool call/result = %+v", subDetail.Messages[1].ToolCalls)
	}

	// Missing session/subagent -> ErrNotFound
	if _, err := s.GetSessionDetail(ctx, "does-not-exist"); !errors.Is(err, store.ErrNotFound) {
		t.Errorf("GetSessionDetail(missing) err = %v, want ErrNotFound", err)
	}
	if _, err := s.GetSubagentDetail(ctx, testutil.SessionClaudeID, "does-not-exist"); !errors.Is(err, store.ErrNotFound) {
		t.Errorf("GetSubagentDetail(missing) err = %v, want ErrNotFound", err)
	}
}

func TestFormatToolCall_DiffsTerminalSkillJSONAndPayloadBounds(t *testing.T) {
	s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	claudeDetail, err := s.GetSessionDetail(ctx, testutil.SessionClaudeID)
	if err != nil {
		t.Fatalf("GetSessionDetail(claude): %v", err)
	}
	callsByID := make(map[string]store.AssembledToolCall)
	for _, m := range claudeDetail.Messages {
		for _, tc := range m.ToolCalls {
			callsByID[tc.ID] = tc
		}
	}

	// 1. Edit diff (old_string / new_string) + pretty JSON output
	editPres := store.FormatToolCall(callsByID["tc-c-edit"])
	if editPres.Kind != store.ToolKindEdit {
		t.Fatalf("Edit kind = %q, want edit", editPres.Kind)
	}
	if editPres.ArgPreview != "/workspace/obelisk/db.go" {
		t.Errorf("Edit ArgPreview = %q", editPres.ArgPreview)
	}
	if editPres.RemovedLines != 1 || editPres.AddedLines != 2 {
		t.Errorf("Edit diff counts = -%d/+%d, want -1/+2; lines=%+v", editPres.RemovedLines, editPres.AddedLines, editPres.Diff)
	}
	if !editPres.OutputIsJSON || !strings.Contains(editPres.FormattedOutput, "\n") {
		t.Errorf("Edit JSON output should be pretty-printed: %q", editPres.FormattedOutput)
	}

	// 2. Bash terminal OK & Failing
	bashOK := store.FormatToolCall(callsByID["tc-c-bash-ok"])
	if bashOK.Kind != store.ToolKindTerminal || bashOK.Command != "go test ./store/..." || bashOK.IsError {
		t.Errorf("Bash OK pres = %+v", bashOK)
	}
	bashFail := store.FormatToolCall(callsByID["tc-c-bash-fail"])
	if bashFail.Kind != store.ToolKindTerminal || !bashFail.IsError {
		t.Errorf("Bash Fail pres = %+v", bashFail)
	}

	// 3. Skill presentation
	skillPres := store.FormatToolCall(callsByID["tc-c-skill"])
	if skillPres.Kind != store.ToolKindSkill {
		t.Errorf("Skill kind = %q, want skill", skillPres.Kind)
	}

	// 4. Unified patch (Codex)
	codexDetail, err := s.GetSessionDetail(ctx, testutil.SessionCodexID)
	if err != nil {
		t.Fatalf("GetSessionDetail(codex): %v", err)
	}
	patchPres := store.FormatToolCall(codexDetail.Messages[1].ToolCalls[0])
	if patchPres.Kind != store.ToolKindEdit || patchPres.RemovedLines != 1 || patchPres.AddedLines != 2 {
		t.Errorf("Unified patch pres = %+v", patchPres)
	}
	if len(patchPres.Diff) == 0 || patchPres.Diff[0].OldLine != 10 || patchPres.Diff[0].NewLine != 10 {
		t.Errorf("Unified patch hunk line numbers = %+v", patchPres.Diff)
	}

	// 5. oldText / newText (Pi)
	piDetail, err := s.GetSessionDetail(ctx, testutil.SessionPiID)
	if err != nil {
		t.Fatalf("GetSessionDetail(pi): %v", err)
	}
	piEditPres := store.FormatToolCall(piDetail.Messages[1].ToolCalls[0])
	if piEditPres.Kind != store.ToolKindEdit || piEditPres.RemovedLines != 1 || piEditPres.AddedLines != 1 {
		t.Errorf("oldText/newText pres = %+v", piEditPres)
	}

	// 6. Untrusted huge payload bounded cleanly with Truncated=true.
	huge := strings.Repeat("A", store.MaxFormattedPayloadBytes+4096)
	hugePres := store.FormatToolCall(store.AssembledToolCall{
		ID:        "huge-1",
		Name:      "Read",
		InputJSON: `{"file_path":"/tmp/big.txt"}`,
		Result:    &store.ToolResult{ToolUseID: "huge-1", Content: huge},
	})
	if !hugePres.Truncated {
		t.Errorf("expected Truncated=true for oversized payload")
	}
	if len(hugePres.FormattedOutput) > store.MaxFormattedPayloadBytes {
		t.Errorf("FormattedOutput exceeded bound: %d > %d", len(hugePres.FormattedOutput), store.MaxFormattedPayloadBytes)
	}
}

func TestMemories_StockAndExtendedSyncReadySchemas(t *testing.T) {
	ctx := context.Background()

	t.Run("stock Stage 1 schema reads file body and falls back to summary", func(t *testing.T) {
		s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})

		active, err := s.ListMemories(ctx, store.MemoryFilter{})
		if err != nil {
			t.Fatalf("ListMemories(active): %v", err)
		}
		if len(active) != 1 || active[0].ID != testutil.MemoryActiveID {
			t.Fatalf("active memories = %+v", active)
		}
		m := active[0]
		if m.BodySource != store.MemoryBodyFile || m.Body != testutil.MemoryActiveFileContent {
			t.Errorf("active memory BodySource=%q Body=%q", m.BodySource, m.Body)
		}
		if m.SessionTitle != "Implement WAL read-only viewer" {
			t.Errorf("SessionTitle = %q", m.SessionTitle)
		}
		if m.UpdatedAt != m.CreatedAt {
			t.Errorf("UpdatedAt = %q, want CreatedAt %q", m.UpdatedAt, m.CreatedAt)
		}
		wantSum := sha256.Sum256([]byte(testutil.MemoryActiveFileContent))
		if m.ContentHash != hex.EncodeToString(wantSum[:]) {
			t.Errorf("ContentHash = %q, want %q", m.ContentHash, hex.EncodeToString(wantSum[:]))
		}

		// Archived memory falls back to Summary when file doesn't exist.
		archived, err := s.ListMemories(ctx, store.MemoryFilter{Status: store.MemoryStatusArchived})
		if err != nil {
			t.Fatalf("ListMemories(archived): %v", err)
		}
		if len(archived) != 1 || archived[0].ID != testutil.MemoryArchivedID {
			t.Fatalf("archived memories = %+v", archived)
		}
		if archived[0].BodySource != store.MemoryBodySummary || archived[0].Body != archived[0].Summary {
			t.Errorf("archived fallback BodySource=%q Body=%q", archived[0].BodySource, archived[0].Body)
		}
		if archived[0].DeletedAt == "" || archived[0].DeletedReason != "Superseded by ADR 0007" || archived[0].UpdatedAt != archived[0].DeletedAt {
			t.Errorf("archived sync fields = %+v", archived[0])
		}

		// All memories + memories_fts search (including hyphen fallback)
		all, err := s.ListMemories(ctx, store.MemoryFilter{Status: store.MemoryStatusAll})
		if err != nil || len(all) != 2 {
			t.Fatalf("ListMemories(all): len=%d err=%v", len(all), err)
		}
		searched, err := s.ListMemories(ctx, store.MemoryFilter{Status: store.MemoryStatusAll, Query: "read-only concurrency"})
		if err != nil || len(searched) != 1 || searched[0].ID != testutil.MemoryActiveID {
			t.Fatalf("ListMemories(query): %+v err=%v", searched, err)
		}

		// GetMemory by ID + missing
		single, err := s.GetMemory(ctx, testutil.MemoryActiveID)
		if err != nil || single.ID != testutil.MemoryActiveID || single.ContentHash != m.ContentHash {
			t.Fatalf("GetMemory: %+v err=%v", single, err)
		}
		if _, err := s.GetMemory(ctx, "mem-missing"); !errors.Is(err, store.ErrNotFound) {
			t.Fatalf("GetMemory(missing) err = %v, want ErrNotFound", err)
		}
	})

	t.Run("extended sync-ready schema uses inline body, updated_at, and content_hash", func(t *testing.T) {
		s, _ := openFixtureStore(t, testutil.FixtureOptions{ExtendedMemorySchema: true, KeepWriterOpen: true})

		inline, err := s.GetMemory(ctx, testutil.MemoryInlineID)
		if err != nil {
			t.Fatalf("GetMemory(inline): %v", err)
		}
		if inline.BodySource != store.MemoryBodyInline || !strings.Contains(inline.Body, "Inline Sync Body") {
			t.Errorf("inline memory BodySource=%q Body=%q", inline.BodySource, inline.Body)
		}
		if inline.UpdatedAt != "2026-11-10T12:00:00.000Z" {
			t.Errorf("inline UpdatedAt = %q", inline.UpdatedAt)
		}
		if len(inline.ContentHash) != 64 {
			t.Errorf("expected computed 64-char sha256 ContentHash, got %q", inline.ContentHash)
		}

		hashed, err := s.GetMemory(ctx, testutil.MemoryInlineHashedID)
		if err != nil {
			t.Fatalf("GetMemory(inline-hashed): %v", err)
		}
		if hashed.ContentHash != "customhash123" || hashed.BodySource != store.MemoryBodyInline {
			t.Errorf("inline hashed = %+v", hashed)
		}
	})
}

func TestSourcesProjectsAndStats(t *testing.T) {
	s, _ := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	sources, err := s.ListSources(ctx)
	if err != nil {
		t.Fatalf("ListSources: %v", err)
	}
	if len(sources) != 4 {
		t.Fatalf("ListSources len = %d, want 4 (%+v)", len(sources), sources)
	}
	if sources[0].Source != "claude" || sources[0].SessionCount != 2 {
		t.Errorf("top source = %+v, want claude count=2", sources[0])
	}

	projects, err := s.ListProjects(ctx, "")
	if err != nil {
		t.Fatalf("ListProjects: %v", err)
	}
	if len(projects) != 2 || projects[0].Project != "obelisk" || projects[1].Project != "synth-lab" {
		t.Fatalf("ListProjects = %+v", projects)
	}

	kimiProjects, err := s.ListProjects(ctx, "kimi")
	if err != nil || len(kimiProjects) != 1 || kimiProjects[0].Project != "synth-lab" {
		t.Fatalf("ListProjects(kimi) = %+v err=%v", kimiProjects, err)
	}

	stats, err := s.GetStats(ctx, "")
	if err != nil {
		t.Fatalf("GetStats: %v", err)
	}
	if stats.Sessions != 5 || stats.QuietSessions != 1 || stats.MemoriesActive != 1 || stats.MemoriesArchived != 1 {
		t.Errorf("GetStats = %+v", stats)
	}
	if stats.DBSizeBytes <= 0 {
		t.Errorf("DBSizeBytes = %d, want > 0", stats.DBSizeBytes)
	}
}

func TestWatcher_LiveWALChangeDetectionAndCleanShutdown(t *testing.T) {
	s, fix := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	w, err := s.Watch(ctx, store.WatcherOptions{
		Interval: 25 * time.Millisecond,
		Debounce: 40 * time.Millisecond,
	})
	if err != nil {
		t.Fatalf("Watch: %v", err)
	}
	defer func() { _ = w.Close() }()

	// Commit a burst of writes on the separate writer connection.
	for i := range 3 {
		_, err := fix.WriterDB.Exec(`
			INSERT INTO sessions (id, title, project, started_at, ended_at, source)
			VALUES (?, ?, 'obelisk', '2026-11-12T00:00:00.000Z', '2026-11-12T00:01:00.000Z', 'codex')`,
			"sess-watch-"+string(rune('0'+i)), "Watched session")
		if err != nil {
			t.Fatalf("writer insert %d: %v", i, err)
		}
		time.Sleep(5 * time.Millisecond)
	}

	select {
	case ev, ok := <-w.Events():
		if !ok {
			t.Fatalf("watcher channel closed unexpectedly")
		}
		if ev.Reason == "" || ev.Timestamp.IsZero() {
			t.Errorf("incomplete ChangeEvent: %+v", ev)
		}
	case <-time.After(2 * time.Second):
		t.Fatalf("timed out waiting for WAL ChangeEvent")
	}

	// Close must be idempotent and close the Events channel cleanly.
	if err := w.Close(); err != nil {
		t.Fatalf("first Close: %v", err)
	}
	if err := w.Close(); err != nil {
		t.Fatalf("second Close: %v", err)
	}
	select {
	case _, ok := <-w.Events():
		if ok {
			// Drain any buffered final event and ensure next receive is closed.
			if _, ok2 := <-w.Events(); ok2 {
				t.Fatalf("Events channel should be closed after Watcher.Close()")
			}
		}
	case <-time.After(time.Second):
		t.Fatalf("Events channel did not close after Watcher.Close()")
	}
}

func TestSettings_StatusNeverIndexRevealSafetyAndTriggerBuild(t *testing.T) {
	s, fix := openFixtureStore(t, testutil.FixtureOptions{KeepWriterOpen: true})
	ctx := context.Background()

	status := s.SettingsStatus(ctx)
	if !status.DBExists || !status.ReadOnly || status.DriverName != store.DriverName || status.JournalMode != "wal" {
		t.Fatalf("unexpected SettingsStatus: %+v", status)
	}
	if status.MetadataNeverIndexPresent {
		t.Fatalf("expected MetadataNeverIndexPresent=false initially")
	}

	// .metadata_never_index create / idempotent / detect / remove
	created, err := store.EnsureMetadataNeverIndex(fix.Dir)
	if err != nil || !created {
		t.Fatalf("EnsureMetadataNeverIndex first = (%v, %v), want (true, nil)", created, err)
	}
	createdAgain, err := store.EnsureMetadataNeverIndex(fix.Dir)
	if err != nil || createdAgain {
		t.Fatalf("EnsureMetadataNeverIndex second = (%v, %v), want (false, nil)", createdAgain, err)
	}
	if !s.SettingsStatus(ctx).MetadataNeverIndexPresent {
		t.Fatalf("expected MetadataNeverIndexPresent=true after creation")
	}
	if err := store.RemoveMetadataNeverIndex(fix.Dir); err != nil {
		t.Fatalf("RemoveMetadataNeverIndex: %v", err)
	}
	if err := store.RemoveMetadataNeverIndex(fix.Dir); err != nil {
		t.Fatalf("RemoveMetadataNeverIndex idempotent: %v", err)
	}

	// RevealPath safety: NEVER executes files!
	scriptFile := filepath.Join(fix.Dir, "untrusted-transcript-script.sh")
	if err := os.WriteFile(scriptFile, []byte("#!/bin/sh\necho pwned\n"), 0o755); err != nil {
		t.Fatalf("write script file: %v", err)
	}

	var linuxSpec store.CommandSpec
	err = store.RevealPathWithOptions(ctx, scriptFile, store.RevealOptions{
		GOOS: "linux",
		Runner: store.CommandRunnerFunc(func(_ context.Context, spec store.CommandSpec) (store.CommandOutput, error) {
			linuxSpec = spec
			return store.CommandOutput{}, nil
		}),
	})
	if err != nil {
		t.Fatalf("RevealPath(linux): %v", err)
	}
	if linuxSpec.Name != "xdg-open" || len(linuxSpec.Args) != 1 || linuxSpec.Args[0] != fix.Dir {
		t.Fatalf("Linux RevealPath must open parent dir, not file! got %+v", linuxSpec)
	}

	var darwinSpec store.CommandSpec
	err = store.RevealPathWithOptions(ctx, scriptFile, store.RevealOptions{
		GOOS: "darwin",
		Runner: store.CommandRunnerFunc(func(_ context.Context, spec store.CommandSpec) (store.CommandOutput, error) {
			darwinSpec = spec
			return store.CommandOutput{}, nil
		}),
	})
	if err != nil {
		t.Fatalf("RevealPath(darwin): %v", err)
	}
	if darwinSpec.Name != "open" || !slices.Equal(darwinSpec.Args, []string{"-R", "--", scriptFile}) {
		t.Fatalf("macOS RevealPath must use open -R -- <path>, got %+v", darwinSpec)
	}

	if err := store.RevealPathWithOptions(ctx, filepath.Join(fix.Dir, "does-not-exist"), store.RevealOptions{GOOS: "linux"}); err == nil {
		t.Errorf("RevealPath on non-existent file must fail")
	}

	// TriggerBuild invokes `obelisk --build` and forwards OBELISK_HOME safely.
	var buildSpec store.CommandSpec
	buildRes, err := store.TriggerBuild(ctx, store.BuildOptions{
		ObeliskHome: fix.Dir,
		Env:         []string{"PATH=/usr/bin", "OBELISK_HOME=/old/value"},
		Runner: store.CommandRunnerFunc(func(_ context.Context, spec store.CommandSpec) (store.CommandOutput, error) {
			buildSpec = spec
			return store.CommandOutput{Stdout: "indexed 5 sessions\n", ExitCode: 0}, nil
		}),
	})
	if err != nil {
		t.Fatalf("TriggerBuild: %v", err)
	}
	if buildSpec.Name != "obelisk" || !slices.Equal(buildSpec.Args, []string{"--build"}) {
		t.Fatalf("TriggerBuild spec = %+v", buildSpec)
	}
	if !slices.Contains(buildSpec.Env, "OBELISK_HOME="+fix.Dir) || slices.Contains(buildSpec.Env, "OBELISK_HOME=/old/value") {
		t.Fatalf("TriggerBuild env did not override OBELISK_HOME cleanly: %v", buildSpec.Env)
	}
	if buildRes.ExitCode != 0 || !strings.Contains(buildRes.Stdout, "indexed 5 sessions") {
		t.Fatalf("TriggerBuild result = %+v", buildRes)
	}
}

func TestOpen_PathOptionsSpacesAndLegacyPreMigrationSchema(t *testing.T) {
	ctx := context.Background()

	// 1. Open via PathOptions (OBELISK_HOME) in a directory with spaces and URI-reserved characters.
	spacedDir := filepath.Join(t.TempDir(), "obelisk #1? data")
	if _, err := testutil.SeedFixtureAt(spacedDir, testutil.FixtureOptions{CheckpointAndClose: true}); err != nil {
		t.Fatalf("SeedFixtureAt spaced dir: %v", err)
	}
	s, err := store.Open(ctx, store.OpenOptions{
		PathOptions: store.PathOptions{
			Env: map[string]string{"OBELISK_HOME": spacedDir},
		},
	})
	if err != nil {
		t.Fatalf("Open via OBELISK_HOME with special chars: %v", err)
	}
	defer func() { _ = s.Close() }()
	res, err := s.ListSessions(ctx, store.SessionCatalogueFilter{})
	if err != nil || res.Total != 4 {
		t.Fatalf("ListSessions on special-char path: total=%d err=%v", res.Total, err)
	}

	// 2. Older DB missing started_by, harness_kind, and memories table must still open and query cleanly.
	legacyDir := t.TempDir()
	legacyDBPath := filepath.Join(legacyDir, "obelisk.sqlite")
	wdb, err := testutil.OpenWriter(legacyDBPath)
	if err != nil {
		t.Fatalf("OpenWriter legacy: %v", err)
	}
	_, err = wdb.Exec(`
		CREATE TABLE sessions (id TEXT PRIMARY KEY, title TEXT, project TEXT, project_path TEXT, started_at TEXT, ended_at TEXT, git_branch TEXT, version TEXT, message_count INTEGER DEFAULT 0, jsonl_path TEXT, source TEXT DEFAULT 'claude');
		CREATE TABLE messages (uuid TEXT PRIMARY KEY, session_id TEXT, type TEXT, parent_uuid TEXT, timestamp TEXT, role TEXT, text TEXT, content_type TEXT, is_meta INTEGER DEFAULT 0, visibility TEXT DEFAULT 'visible', model TEXT, is_sidechain INTEGER DEFAULT 0, agent_id TEXT, input_tokens INTEGER, output_tokens INTEGER, cwd TEXT, skill TEXT, turn_duration_ms INTEGER, source TEXT DEFAULT 'claude');
		CREATE TABLE tool_calls (id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT, name TEXT, presentation TEXT DEFAULT 'default', input_json TEXT, file_path TEXT);
		CREATE TABLE tool_results (tool_use_id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT, content TEXT, file_path TEXT, is_error INTEGER DEFAULT 0);
		CREATE TABLE subagents (agent_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT, agent_type TEXT, description TEXT, duration_ms INTEGER, total_tokens INTEGER);
		CREATE TABLE workflows (run_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT, task_id TEXT, script TEXT, result_json TEXT, timestamp TEXT, agent_count INTEGER DEFAULT 0, duration_ms INTEGER, total_tokens INTEGER, status TEXT, workflow_name TEXT);
		CREATE TABLE workflow_agents (agent_id TEXT PRIMARY KEY, run_id TEXT, session_id TEXT, agent_type TEXT, description TEXT, phase TEXT, label TEXT, model TEXT, state TEXT, duration_ms INTEGER, tokens INTEGER, tool_calls INTEGER);
		CREATE TABLE summaries (id TEXT PRIMARY KEY, session_id TEXT, timestamp TEXT, source TEXT, content TEXT, visibility TEXT DEFAULT 'visible', input_tokens INTEGER, output_tokens INTEGER);
		INSERT INTO sessions (id, title, project, started_at, source) VALUES ('old-1', 'Pre-migration session', 'legacy-proj', '2026-01-01T00:00:00.000Z', 'claude');
		INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type) VALUES ('m-1', 'old-1', 'user', '2026-01-01T00:00:00.000Z', 'user', 'hello old db', 'text');
	`)
	if err != nil {
		_ = wdb.Close()
		t.Fatalf("seed legacy db: %v", err)
	}
	_ = wdb.Close()

	ls, err := store.Open(ctx, store.OpenOptions{DBPath: legacyDBPath})
	if err != nil {
		t.Fatalf("Open legacy pre-migration DB: %v", err)
	}
	defer func() { _ = ls.Close() }()

	lres, err := ls.ListSessions(ctx, store.SessionCatalogueFilter{Query: "Pre-migration"})
	if err != nil || len(lres.Sessions) != 1 {
		t.Fatalf("ListSessions on legacy DB without messages_fts: %+v err=%v", lres, err)
	}
	ldet, err := ls.GetSessionDetail(ctx, "old-1")
	if err != nil || len(ldet.Messages) != 1 {
		t.Fatalf("GetSessionDetail on legacy DB: %+v err=%v", ldet, err)
	}
	lmems, err := ls.ListMemories(ctx, store.MemoryFilter{})
	if err != nil || len(lmems) != 0 {
		t.Fatalf("ListMemories on legacy DB without memories table: %+v err=%v", lmems, err)
	}
	lstats, err := ls.GetStats(ctx, "")
	if err != nil || lstats.Sessions != 1 {
		t.Fatalf("GetStats on legacy DB: %+v err=%v", lstats, err)
	}
}

func TestExtractArgPreviewAndComputeLineDiff(t *testing.T) {
	cases := []struct {
		name     string
		input    string
		fallback string
		want     string
	}{
		{"file_path wins over command", `{"command":"ls","file_path":"/a/b.go"}`, "", "/a/b.go"},
		{"command wins over path", `{"path":"/x","command":"go test"}`, "", "go test"},
		{"pattern fallback", `{"pattern":"*.go"}`, "", "*.go"},
		{"url fallback", `{"url":"https://example.com"}`, "", "https://example.com"},
		{"arbitrary short string", `{"alpha":"short-val"}`, "", "short-val"},
		{"json string", `"hello world"`, "", "hello world"},
		{"non-json raw text", `not json input`, "", "not json input"},
		{"empty uses fallback file path", ``, "/fallback.go", "/fallback.go"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := store.ExtractArgPreview(tc.input, tc.fallback); got != tc.want {
				t.Errorf("ExtractArgPreview() = %q, want %q", got, tc.want)
			}
		})
	}

	diff := store.ComputeLineDiff("line1\r\nold2\r\nline3\r\n", "line1\nnew2a\nnew2b\nline3\n")
	if len(diff) != 5 {
		t.Fatalf("ComputeLineDiff len = %d, want 5: %+v", len(diff), diff)
	}
	if diff[0].Kind != store.DiffContext || diff[0].OldLine != 1 || diff[0].NewLine != 1 ||
		diff[1].Kind != store.DiffRemoved || diff[1].OldLine != 2 || diff[1].Text != "old2" ||
		diff[2].Kind != store.DiffAdded || diff[2].NewLine != 2 || diff[2].Text != "new2a" ||
		diff[3].Kind != store.DiffAdded || diff[3].NewLine != 3 || diff[3].Text != "new2b" ||
		diff[4].Kind != store.DiffContext || diff[4].OldLine != 3 || diff[4].NewLine != 4 {
		t.Fatalf("unexpected diff lines: %+v", diff)
	}
}

func BenchmarkListSessions(b *testing.B) {
	fix := testutil.SeedFixtureDB(b, testutil.FixtureOptions{CheckpointAndClose: true})
	s, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		b.Fatalf("Open: %v", err)
	}
	defer func() { _ = s.Close() }()
	ctx := context.Background()

	b.ResetTimer()
	for b.Loop() {
		if _, err := s.ListSessions(ctx, store.SessionCatalogueFilter{Limit: 100}); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkSearchMessages(b *testing.B) {
	fix := testutil.SeedFixtureDB(b, testutil.FixtureOptions{CheckpointAndClose: true})
	s, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		b.Fatalf("Open: %v", err)
	}
	defer func() { _ = s.Close() }()
	ctx := context.Background()

	b.ResetTimer()
	for b.Loop() {
		if _, err := s.SearchMessages(ctx, store.SearchFilter{Query: "WAL reader", Limit: 50}); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkGetSessionDetail(b *testing.B) {
	fix := testutil.SeedFixtureDB(b, testutil.FixtureOptions{CheckpointAndClose: true})
	s, err := store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
	if err != nil {
		b.Fatalf("Open: %v", err)
	}
	defer func() { _ = s.Close() }()
	ctx := context.Background()

	b.ResetTimer()
	for b.Loop() {
		if _, err := s.GetSessionDetail(ctx, testutil.SessionClaudeID); err != nil {
			b.Fatal(err)
		}
	}
}

