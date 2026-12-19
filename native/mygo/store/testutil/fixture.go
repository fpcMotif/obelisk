// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package testutil

import (
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/liustack/sqlite"
)

// Well-known fixture identifiers shared across store, uiapp, and tui test suites.
const (
	SessionClaudeID = "sess-claude-001"
	SessionCodexID  = "sess-codex-002"
	SessionKimiID   = "sess-kimi-003"
	SessionPiID     = "sess-pi-004"
	SessionQuietID  = "sess-quiet-005"

	SubagentPrimaryID = "sub-claude-01"
	WorkflowRunID     = "wf-run-01"

	MemoryActiveID       = "mem-active-001"
	MemoryArchivedID     = "mem-archived-002"
	MemoryInlineID       = "mem-inline-003"
	MemoryInlineHashedID = "mem-inline-004"

	MemoryActiveFileContent = "# WAL Architecture\n\nAlways open obelisk.sqlite with mode=ro and query_only(1).\nNever lock writer.lock.sqlite from read-only clients.\n"
)

// CoreSchemaSQL is a verbatim copy of packages/core/src/schema.sql.
const CoreSchemaSQL = `-- Copyright (C) 2026 tommy0103 and contributors.
-- SPDX-License-Identifier: AGPL-3.0-only

-- Shared Obelisk Core schema.
CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY, title TEXT, project TEXT, project_path TEXT,
  started_at TEXT, ended_at TEXT, git_branch TEXT, version TEXT,
  message_count INTEGER DEFAULT 0, jsonl_path TEXT, source TEXT DEFAULT 'claude',
  started_by TEXT);
CREATE TABLE IF NOT EXISTS messages (
  uuid TEXT PRIMARY KEY, session_id TEXT, type TEXT, parent_uuid TEXT,
  timestamp TEXT, role TEXT, text TEXT, content_type TEXT,
  is_meta INTEGER DEFAULT 0, visibility TEXT DEFAULT 'visible', model TEXT,
  is_sidechain INTEGER DEFAULT 0, agent_id TEXT,
  input_tokens INTEGER, output_tokens INTEGER,
  cwd TEXT, skill TEXT, turn_duration_ms INTEGER,
  source TEXT DEFAULT 'claude', harness_kind TEXT);
CREATE TABLE IF NOT EXISTS tool_calls (
  id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
  name TEXT, presentation TEXT DEFAULT 'default', input_json TEXT, file_path TEXT);
CREATE TABLE IF NOT EXISTS tool_results (
  tool_use_id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
  content TEXT, file_path TEXT, is_error INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS subagents (
  agent_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT,
  agent_type TEXT, description TEXT, duration_ms INTEGER, total_tokens INTEGER);
CREATE TABLE IF NOT EXISTS workflows (
  run_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT, task_id TEXT,
  script TEXT, result_json TEXT, timestamp TEXT, agent_count INTEGER DEFAULT 0,
  duration_ms INTEGER, total_tokens INTEGER, status TEXT, workflow_name TEXT);
CREATE TABLE IF NOT EXISTS workflow_agents (
  agent_id TEXT PRIMARY KEY, run_id TEXT, session_id TEXT,
  agent_type TEXT, description TEXT,
  phase TEXT, label TEXT, model TEXT, state TEXT,
  duration_ms INTEGER, tokens INTEGER, tool_calls INTEGER);
CREATE TABLE IF NOT EXISTS index_state (
  jsonl_path TEXT PRIMARY KEY, mtime REAL, lines_processed INTEGER, replay_required INTEGER NOT NULL DEFAULT 0, cursor TEXT);
CREATE TABLE IF NOT EXISTS summaries (
  id TEXT PRIMARY KEY, session_id TEXT, timestamp TEXT,
  source TEXT, content TEXT, visibility TEXT DEFAULT 'visible',
  input_tokens INTEGER, output_tokens INTEGER);
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
  uuid UNINDEXED, session_id UNINDEXED, text, content=messages, content_rowid=rowid);
CREATE TRIGGER IF NOT EXISTS messages_fts_ai AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts(rowid, uuid, session_id, text)
  VALUES (new.rowid, new.uuid, new.session_id, new.text);
END;
CREATE TRIGGER IF NOT EXISTS messages_fts_ad AFTER DELETE ON messages BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, uuid, session_id, text)
  VALUES ('delete', old.rowid, old.uuid, old.session_id, old.text);
END;
CREATE TRIGGER IF NOT EXISTS messages_fts_au AFTER UPDATE ON messages BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, uuid, session_id, text)
  VALUES ('delete', old.rowid, old.uuid, old.session_id, old.text);
  INSERT INTO messages_fts(rowid, uuid, session_id, text)
  VALUES (new.rowid, new.uuid, new.session_id, new.text);
END;
CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id);
CREATE INDEX IF NOT EXISTS idx_messages_agent ON messages(agent_id);
CREATE INDEX IF NOT EXISTS idx_messages_ts ON messages(session_id, timestamp);
CREATE INDEX IF NOT EXISTS idx_messages_main_timeline
  ON messages(session_id, timestamp, uuid)
  WHERE agent_id IS NULL AND COALESCE(visibility, 'visible') = 'visible';
CREATE INDEX IF NOT EXISTS idx_messages_time ON messages(timestamp);
CREATE INDEX IF NOT EXISTS idx_sessions_source ON sessions(source);
CREATE INDEX IF NOT EXISTS idx_sessions_catalogue_order
  ON sessions(COALESCE(ended_at, started_at) DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_sessions_project_start ON sessions(project, started_at);
CREATE INDEX IF NOT EXISTS idx_messages_source ON messages(source);
CREATE INDEX IF NOT EXISTS idx_messages_usage_day
  ON messages(timestamp, COALESCE(source, 'claude'), input_tokens, output_tokens)
  WHERE input_tokens IS NOT NULL OR output_tokens IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_messages_turn_duration
  ON messages(turn_duration_ms DESC, COALESCE(source, 'claude'))
  WHERE turn_duration_ms IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tc_session_name ON tool_calls(session_id, name);
CREATE INDEX IF NOT EXISTS idx_tc_message ON tool_calls(message_uuid);
CREATE INDEX IF NOT EXISTS idx_tc_file ON tool_calls(file_path);
CREATE INDEX IF NOT EXISTS idx_tr_session ON tool_results(session_id);
CREATE INDEX IF NOT EXISTS idx_tr_message ON tool_results(message_uuid);
CREATE INDEX IF NOT EXISTS idx_tr_failure_session ON tool_results(session_id)
  WHERE is_error = 1 OR content LIKE 'Exit code %';
CREATE INDEX IF NOT EXISTS idx_sa_session ON subagents(session_id);
CREATE INDEX IF NOT EXISTS idx_wf_session ON workflows(session_id);
CREATE INDEX IF NOT EXISTS idx_wa_run ON workflow_agents(run_id);
CREATE INDEX IF NOT EXISTS idx_summaries_session ON summaries(session_id);
CREATE TABLE IF NOT EXISTS memories (
  id TEXT PRIMARY KEY, session_id TEXT, project TEXT,
  message_start TEXT, message_end TEXT,
  path TEXT, anchors TEXT, summary TEXT, created_at TEXT,
  deleted_at TEXT, deleted_reason TEXT);
CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
  id UNINDEXED, path, summary,
  content=memories, content_rowid=rowid,
  tokenize='unicode61 remove_diacritics 1');
CREATE TRIGGER IF NOT EXISTS memories_fts_ai AFTER INSERT ON memories BEGIN
  INSERT INTO memories_fts(rowid, id, path, summary)
  VALUES (new.rowid, new.id, new.path, new.summary);
END;
CREATE TRIGGER IF NOT EXISTS memories_fts_ad AFTER DELETE ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, id, path, summary)
  VALUES ('delete', old.rowid, old.id, old.path, old.summary);
END;
CREATE TRIGGER IF NOT EXISTS memories_fts_au AFTER UPDATE ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, id, path, summary)
  VALUES ('delete', old.rowid, old.id, old.path, old.summary);
  INSERT INTO memories_fts(rowid, id, path, summary)
  VALUES (new.rowid, new.id, new.path, new.summary);
END;
CREATE INDEX IF NOT EXISTS idx_memories_project ON memories(project);
CREATE INDEX IF NOT EXISTS idx_memories_session ON memories(session_id);
CREATE INDEX IF NOT EXISTS idx_memories_created ON memories(created_at);
`

// FixtureOptions configures how SeedFixtureDB creates and closes the test database.
type FixtureOptions struct {
	// ExtendedMemorySchema adds sync-ready columns (body, updated_at, content_hash) to memories.
	ExtendedMemorySchema bool
	// CheckpointAndClose checkpoints WAL cleanly and closes the writer connection so
	// -wal and -shm files are removed on disk.
	CheckpointAndClose bool
	// KeepWriterOpen keeps a read-write SQLite connection open so active -wal/-shm files remain on disk.
	KeepWriterOpen bool
}

// SeededFixture holds paths and optional open writer handle for a seeded test database.
type SeededFixture struct {
	Dir            string
	DBPath         string
	WriterLockPath string
	MemoryFilePath string
	WriterDB       *sql.DB
}

// SeedFixtureDB creates a realistic multi-provider Obelisk SQLite database in t.TempDir().
func SeedFixtureDB(t testing.TB, opts FixtureOptions) *SeededFixture {
	t.Helper()

	dir := t.TempDir()
	fix, err := SeedFixtureAt(dir, opts)
	if err != nil {
		t.Fatalf("seed fixture db: %v", err)
	}
	if fix.WriterDB != nil {
		t.Cleanup(func() {
			_ = fix.WriterDB.Close()
		})
	}
	return fix
}

// SeedFixtureAt creates a realistic multi-provider Obelisk SQLite database under dir.
func SeedFixtureAt(dir string, opts FixtureOptions) (*SeededFixture, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("mkdir fixture dir: %w", err)
	}

	memDir := filepath.Join(dir, "memories")
	if err := os.MkdirAll(memDir, 0o755); err != nil {
		return nil, fmt.Errorf("mkdir memories dir: %w", err)
	}
	memFile := filepath.Join(memDir, "wal-architecture.md")
	if err := os.WriteFile(memFile, []byte(MemoryActiveFileContent), 0o644); err != nil {
		return nil, fmt.Errorf("write memory file: %w", err)
	}

	dbPath := filepath.Join(dir, "obelisk.sqlite")
	db, err := OpenWriter(dbPath)
	if err != nil {
		return nil, err
	}

	if err := seedSchemaAndRows(db, memFile, opts.ExtendedMemorySchema); err != nil {
		_ = db.Close()
		return nil, err
	}

	fix := &SeededFixture{
		Dir:            dir,
		DBPath:         dbPath,
		WriterLockPath: filepath.Join(dir, "writer.lock.sqlite"),
		MemoryFilePath: memFile,
	}

	if opts.KeepWriterOpen {
		fix.WriterDB = db
		return fix, nil
	}

	if opts.CheckpointAndClose {
		if _, err := db.Exec(`PRAGMA wal_checkpoint(TRUNCATE)`); err != nil {
			_ = db.Close()
			return nil, fmt.Errorf("wal_checkpoint(TRUNCATE): %w", err)
		}
	}
	if err := db.Close(); err != nil {
		return nil, fmt.Errorf("close seeded writer db: %w", err)
	}
	return fix, nil
}

// OpenWriter opens a read-write WAL connection via github.com/liustack/sqlite for test seeding or concurrent-write tests.
func OpenWriter(dbPath string) (*sql.DB, error) {
	dsn := "file:" + escapeSQLiteURIPath(dbPath) + "?_pragma=journal_mode(WAL)&_pragma=busy_timeout(2000)"
	db, err := sqlite.Open(dsn)
	if err != nil {
		return nil, fmt.Errorf("open writer db %s: %w", dbPath, err)
	}
	db.SetMaxOpenConns(1)
	return db, nil
}

// AcquireWriterLock opens writer.lock.sqlite and holds BEGIN IMMEDIATE until release is called.
func AcquireWriterLock(lockPath string) (release func() error, err error) {
	dsn := "file:" + escapeSQLiteURIPath(lockPath) + "?_txlock=deferred&_pragma=busy_timeout(250)"
	db, err := sqlite.Open(dsn)
	if err != nil {
		return nil, fmt.Errorf("open writer lock db: %w", err)
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec(`BEGIN IMMEDIATE`); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("begin immediate on writer lock: %w", err)
	}
	return func() error {
		_, _ = db.Exec(`ROLLBACK`)
		return db.Close()
	}, nil
}

func escapeSQLiteURIPath(path string) string {
	slash := filepath.ToSlash(path)
	var b []byte
	for i := 0; i < len(slash); i++ {
		switch slash[i] {
		case '%':
			b = append(b, "%25"...)
		case '?':
			b = append(b, "%3F"...)
		case '#':
			b = append(b, "%23"...)
		default:
			b = append(b, slash[i])
		}
	}
	return string(b)
}

func seedSchemaAndRows(db *sql.DB, memFilePath string, extendedMemorySchema bool) error {
	if _, err := db.Exec(CoreSchemaSQL); err != nil {
		return fmt.Errorf("install CoreSchemaSQL: %w", err)
	}

	if extendedMemorySchema {
		for _, ddl := range []string{
			`ALTER TABLE memories ADD COLUMN body TEXT`,
			`ALTER TABLE memories ADD COLUMN updated_at TEXT`,
			`ALTER TABLE memories ADD COLUMN content_hash TEXT`,
		} {
			if _, err := db.Exec(ddl); err != nil {
				return fmt.Errorf("extend memories schema (%s): %w", ddl, err)
			}
		}
	}

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()

	// Sessions across claude, codex, kimi, pi, plus one quiet (untitled) session.
	sessions := [][]any{
		{SessionClaudeID, "Implement WAL read-only viewer", "obelisk", "/workspace/obelisk", "2026-11-10T10:00:00.000Z", "2026-11-10T10:15:00.000Z", "main", "1.0.0", 11, "/logs/claude-001.jsonl", "claude", nil},
		{SessionCodexID, "Port session-detail seam to Go", "obelisk", "/workspace/obelisk", "2026-11-10T08:00:00.000Z", "2026-11-10T09:30:00.000Z", "feat/mygo-store", "0.9.0", 5, "/logs/codex-002.jsonl", "codex", nil},
		{SessionKimiID, "Synthesizer DSP experiments", "synth-lab", "/workspace/synth-lab", "2026-11-09T14:00:00.000Z", nil, "exp/audio", "2.1.0", 3, "/logs/kimi-003.jsonl", "kimi", nil},
		{SessionPiID, "Branch compaction verification", "synth-lab", "/workspace/synth-lab", "2026-11-08T12:00:00.000Z", "2026-11-08T13:00:00.000Z", "main", "0.5.0", 4, "/logs/pi-004.jsonl", "pi", nil},
		{SessionQuietID, "", "obelisk", "/workspace/obelisk", "2026-11-10T11:00:00.000Z", "2026-11-10T11:05:00.000Z", "main", "1.0.0", 1, "/logs/quiet-005.jsonl", "claude", "agent"},
	}
	for _, s := range sessions {
		if _, err := tx.Exec(`
			INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source, started_by)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, s...); err != nil {
			return fmt.Errorf("insert session %v: %w", s[0], err)
		}
	}

	// Messages:
	// (uuid, session_id, type, parent_uuid, timestamp, role, text, content_type, is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens, cwd, skill, turn_duration_ms, source, harness_kind)
	messages := [][]any{
		// Claude main timeline
		{"msg-c-01", SessionClaudeID, "user", nil, "2026-11-10T10:00:00.000Z", "user", "Please inspect the WAL reader and fix FTS5 snippet quoting.", "text", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-02", SessionClaudeID, "assistant", "msg-c-01", "2026-11-10T10:01:00.000Z", "assistant", "I will review the database opener and patch the diff formatter.", "text", 0, "visible", "claude-opus-4-6", 0, nil, 1000, 250, "/workspace/obelisk", nil, 1450, "claude", nil},
		// Parent-linked :think sharing exact same timestamp as parent msg-c-02 (sorts AFTER parent!).
		{"msg-c-02:think", SessionClaudeID, "assistant", "msg-c-02", "2026-11-10T10:01:00.000Z", "assistant", "Check WAL mode=ro semantics before editing.", "thinking", 0, "visible", "claude-opus-4-6", 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-03", SessionClaudeID, "assistant", "msg-c-02", "2026-11-10T10:02:00.000Z", "assistant", "", "tool_use", 0, "visible", "claude-opus-4-6", 0, nil, 900, 180, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-03-res1", SessionClaudeID, "user", "msg-c-03", "2026-11-10T10:02:10.000Z", "user", "wrote 5 bytes", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-03-res2", SessionClaudeID, "user", "msg-c-03-res1", "2026-11-10T10:02:20.000Z", "user", "", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-04", SessionClaudeID, "assistant", "msg-c-03-res2", "2026-11-10T10:03:00.000Z", "assistant", "Running test commands now.", "tool_use", 0, "visible", "claude-opus-4-6", 0, nil, 700, 120, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-04-res1", SessionClaudeID, "user", "msg-c-04", "2026-11-10T10:03:10.000Z", "user", "PASS", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-04-res2", SessionClaudeID, "user", "msg-c-04-res1", "2026-11-10T10:03:20.000Z", "user", "Exit code 1", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		// Standalone skill tool_use + skill_instructions + subsequent tool_use (must NOT merge into skillOnly!).
		{"msg-c-05", SessionClaudeID, "assistant", "msg-c-04-res2", "2026-11-10T10:04:00.000Z", "assistant", "", "tool_use", 0, "visible", "claude-opus-4-6", 0, nil, 500, 90, "/workspace/obelisk", "adapter-review", nil, "claude", nil},
		{"msg-c-05-res", SessionClaudeID, "user", "msg-c-05", "2026-11-10T10:04:10.000Z", "user", "loaded skill", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-05-instr", SessionClaudeID, "user", "msg-c-05-res", "2026-11-10T10:04:20.000Z", "user", "# Adapter Review\nVerify ADR 0007 conformance.", "skill_instructions", 1, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", "adapter-review", nil, "claude", "skill_instructions"},
		{"msg-c-06", SessionClaudeID, "assistant", "msg-c-05-instr", "2026-11-10T10:05:00.000Z", "assistant", "", "tool_use", 0, "visible", "claude-opus-4-6", 0, nil, 600, 110, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-06-res", SessionClaudeID, "user", "msg-c-06", "2026-11-10T10:05:30.000Z", "user", "delegated done", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		// Inactive, hidden, and meta messages for filtering assertions.
		{"msg-c-inactive", SessionClaudeID, "assistant", "msg-c-06-res", "2026-11-10T10:06:00.000Z", "assistant", "inactive_sentinel_xyz superseded draft", "text", 0, "inactive", "claude-opus-4-6", 0, nil, 100, 50, "/workspace/obelisk", nil, nil, "claude", nil},
		{"msg-c-hidden", SessionClaudeID, "user", "msg-c-06-res", "2026-11-10T10:06:10.000Z", "user", "hidden_sentinel_xyz transport envelope", "text", 0, "hidden", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", "context_envelope"},
		{"msg-c-meta", SessionClaudeID, "system", "msg-c-06-res", "2026-11-10T10:07:00.000Z", "system", "meta_sentinel_xyz system harness notice", "text", 1, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", "system_reminder"},

		// Claude subagent messages (agent_id = SubagentPrimaryID)
		{"sub-msg-1", SessionClaudeID, "user", nil, "2026-11-10T10:05:05.000Z", "user", "Inspect messages_fts triggers.", "text", 0, "visible", nil, 1, SubagentPrimaryID, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"sub-msg-2", SessionClaudeID, "assistant", "sub-msg-1", "2026-11-10T10:05:06.000Z", "assistant", "Checking external content triggers.", "thinking", 0, "visible", "claude-sonnet-4-6", 1, SubagentPrimaryID, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"sub-msg-3", SessionClaudeID, "assistant", "sub-msg-2", "2026-11-10T10:05:07.000Z", "assistant", "", "tool_use", 0, "visible", "claude-sonnet-4-6", 1, SubagentPrimaryID, 120, 80, "/workspace/obelisk", nil, nil, "claude", nil},
		{"sub-msg-4", SessionClaudeID, "user", "sub-msg-3", "2026-11-10T10:05:08.000Z", "user", "CREATE TRIGGER messages_fts_ai...", "tool_result", 0, "visible", nil, 1, SubagentPrimaryID, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
		{"sub-msg-5", SessionClaudeID, "assistant", "sub-msg-4", "2026-11-10T10:05:09.000Z", "assistant", "All three FTS5 triggers are healthy.", "text", 0, "visible", "claude-sonnet-4-6", 1, SubagentPrimaryID, 50, 50, "/workspace/obelisk", nil, nil, "claude", nil},
		{"sub-msg-hidden", SessionClaudeID, "user", "sub-msg-5", "2026-11-10T10:05:10.000Z", "user", "subagent_hidden_sentinel envelope", "text", 0, "hidden", nil, 1, SubagentPrimaryID, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},

		// Codex session: consecutive thinking run + trailing tool_use absorption + punctuation tokens
		{"msg-x-00", SessionCodexID, "user", nil, "2026-11-10T08:00:00.000Z", "user", "Port writer-lease and go:embed handling for v0.10.0 with exact phrase match verification.", "text", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "codex", nil},
		{"msg-x-t1", SessionCodexID, "assistant", "msg-x-00", "2026-11-10T08:01:00.000Z", "assistant", "First reasoning step.", "thinking", 0, "visible", "gpt-5-codex", 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "codex", nil},
		{"msg-x-t2", SessionCodexID, "assistant", "msg-x-t1", "2026-11-10T08:01:05.000Z", "assistant", "Second reasoning step.", "thinking", 0, "visible", "gpt-5-codex", 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "codex", nil},
		{"msg-x-01", SessionCodexID, "assistant", "msg-x-t2", "2026-11-10T08:01:10.000Z", "assistant", "Applying unified patch for exact phrase match and writer-lease isolation.", "text", 0, "visible", "gpt-5-codex", 0, nil, 800, 220, "/workspace/obelisk", nil, 2100, "codex", nil},
		{"msg-x-02", SessionCodexID, "assistant", "msg-x-01", "2026-11-10T08:01:20.000Z", "assistant", "", "tool_use", 0, "visible", "gpt-5-codex", 0, nil, 200, 80, "/workspace/obelisk", nil, nil, "codex", nil},
		{"msg-x-02-res", SessionCodexID, "user", "msg-x-02", "2026-11-10T08:01:25.000Z", "user", "patch applied", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "codex", nil},

		// Kimi session: standalone trailing thinking message (no following assistant message)
		{"msg-k-01", SessionKimiID, "user", nil, "2026-11-09T14:00:00.000Z", "user", "Design a low-pass filter oscillator.", "text", 0, "visible", nil, 0, nil, nil, nil, "/workspace/synth-lab", nil, nil, "kimi", nil},
		{"msg-k-02", SessionKimiID, "assistant", "msg-k-01", "2026-11-09T14:01:00.000Z", "assistant", "Here is a biquad low-pass filter implementation.", "text", 0, "visible", "kimi-k2", 0, nil, 400, 180, "/workspace/synth-lab", nil, nil, "kimi", nil},
		{"msg-k-think", SessionKimiID, "assistant", "msg-k-02", "2026-11-09T14:02:00.000Z", "assistant", "Standalone trailing reflection.", "thinking", 0, "visible", "kimi-k2", 0, nil, nil, nil, "/workspace/synth-lab", nil, nil, "kimi", nil},

		// Pi session: branched session with inactive superseded leaf + oldText/newText edit tool
		{"msg-p-01", SessionPiID, "user", nil, "2026-11-08T12:00:00.000Z", "user", "Refactor synth gain staging.", "text", 0, "visible", nil, 0, nil, nil, nil, "/workspace/synth-lab", nil, nil, "pi", nil},
		{"msg-p-old", SessionPiID, "assistant", "msg-p-01", "2026-11-08T12:05:00.000Z", "assistant", "Abandoned branch attempt pi_inactive_sentinel.", "text", 0, "inactive", "pi-model", 0, nil, 300, 100, "/workspace/synth-lab", nil, nil, "pi", nil},
		{"msg-p-02", SessionPiID, "assistant", "msg-p-01", "2026-11-08T12:10:00.000Z", "assistant", "", "tool_use", 0, "visible", "pi-model", 0, nil, 350, 120, "/workspace/synth-lab", nil, nil, "pi", nil},
		{"msg-p-02-res", SessionPiID, "user", "msg-p-02", "2026-11-08T12:10:05.000Z", "user", "updated gain.go", "tool_result", 0, "visible", nil, 0, nil, nil, nil, "/workspace/synth-lab", nil, nil, "pi", nil},

		// Quiet session message
		{"msg-q-01", SessionQuietID, "user", nil, "2026-11-10T11:00:00.000Z", "user", "Quiet background ping.", "text", 0, "visible", nil, 0, nil, nil, nil, "/workspace/obelisk", nil, nil, "claude", nil},
	}
	for _, m := range messages {
		if _, err := tx.Exec(`
			INSERT INTO messages (
				uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
				is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
				cwd, skill, turn_duration_ms, source, harness_kind
			) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, m...); err != nil {
			return fmt.Errorf("insert message %v: %w", m[0], err)
		}
	}

	// Tool calls — deliberately insert Write before Edit on msg-c-03 so rowid order
	// differs from alphabetical (session_id, name) index order!
	toolCalls := [][]any{
		{"tc-c-write", "msg-c-03", SessionClaudeID, "Write", "default", `{"file_path":"/workspace/obelisk/notes.md","content":"hello"}`, "/workspace/obelisk/notes.md"},
		{"tc-c-edit", "msg-c-03", SessionClaudeID, "Edit", "default", `{"file_path":"/workspace/obelisk/db.go","old_string":"func Open() {\n\tmode := \"rw\"\n\treturn\n}\n","new_string":"func Open() {\n\tmode := \"ro\"\n\tqueryOnly := true\n\treturn\n}\n"}`, "/workspace/obelisk/db.go"},
		{"tc-c-bash-ok", "msg-c-04", SessionClaudeID, "Bash", "default", `{"command":"go test ./store/...","description":"Run store unit tests"}`, nil},
		{"tc-c-bash-fail", "msg-c-04", SessionClaudeID, "Bash", "default", `{"command":"go test -race ./bad","description":"Check failing test"}`, nil},
		{"tc-c-skill", "msg-c-05", SessionClaudeID, "Skill", "skill", `{"name":"adapter-review","description":"Run adapter conformance check"}`, nil},
		{"tc-c-subagent", "msg-c-06", SessionClaudeID, "Task", "default", `{"description":"Audit FTS5 queries"}`, nil},
		{"tc-c-workflow", "msg-c-06", SessionClaudeID, "Workflow", "default", `{"name":"verify-suite"}`, nil},
		{"tc-sub-read", "sub-msg-3", SessionClaudeID, "Read", "default", `{"file_path":"/workspace/obelisk/packages/core/src/schema.sql"}`, "/workspace/obelisk/packages/core/src/schema.sql"},
		{"tc-x-patch", "msg-x-02", SessionCodexID, "apply_patch", "default", `{"file_path":"/workspace/obelisk/store/db.go","patch":"@@ -10,3 +10,4 @@\n ctx := context.Background()\n-db, err := openRW(path)\n+db, err := openRO(path)\n+defer db.Close()\n return db, err\n"}`, "/workspace/obelisk/store/db.go"},
		{"tc-p-edit", "msg-p-02", SessionPiID, "edit_file", "default", `{"path":"/workspace/synth-lab/gain.go","oldText":"const gain = 1.0\n","newText":"const gain = 0.75\n"}`, "/workspace/synth-lab/gain.go"},
	}
	for _, tc := range toolCalls {
		if _, err := tx.Exec(`
			INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path)
			VALUES (?, ?, ?, ?, ?, ?, ?)`, tc...); err != nil {
			return fmt.Errorf("insert tool_call %v: %w", tc[0], err)
		}
	}

	toolResults := [][]any{
		{"tc-c-write", "msg-c-03-res1", SessionClaudeID, "wrote 5 bytes", "/workspace/obelisk/notes.md", 0},
		{"tc-c-edit", "msg-c-03-res2", SessionClaudeID, `{"ok":true,"lines":2}`, "/workspace/obelisk/db.go", 0},
		{"tc-c-bash-ok", "msg-c-04-res1", SessionClaudeID, "PASS\nok store 0.12s", nil, 0},
		{"tc-c-bash-fail", "msg-c-04-res2", SessionClaudeID, "Exit code 1\nFAIL ./bad", nil, 1},
		{"tc-c-skill", "msg-c-05-res", SessionClaudeID, "loaded skill", nil, 0},
		{"tc-c-subagent", "msg-c-06-res", SessionClaudeID, "subagent completed", nil, 0},
		{"tc-c-workflow", "msg-c-06-res", SessionClaudeID, "workflow completed", nil, 0},
		{"tc-sub-read", "sub-msg-4", SessionClaudeID, "CREATE TRIGGER messages_fts_ai...", "/workspace/obelisk/packages/core/src/schema.sql", 0},
		{"tc-x-patch", "msg-x-02-res", SessionCodexID, "patch applied", "/workspace/obelisk/store/db.go", 0},
		{"tc-p-edit", "msg-p-02-res", SessionPiID, "updated gain.go", "/workspace/synth-lab/gain.go", 0},
	}
	for _, tr := range toolResults {
		if _, err := tx.Exec(`
			INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
			VALUES (?, ?, ?, ?, ?, ?)`, tr...); err != nil {
			return fmt.Errorf("insert tool_result %v: %w", tr[0], err)
		}
	}

	// Subagent (total_tokens NULL to verify ADR 0010 derived fallback from subagent messages: 120+80+50+50 = 300).
	if _, err := tx.Exec(`
		INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
		VALUES (?, ?, ?, ?, ?, ?, ?)`,
		SubagentPrimaryID, SessionClaudeID, "tc-c-subagent", "explore", "Audit FTS5 queries", 1250, nil); err != nil {
		return fmt.Errorf("insert subagent: %w", err)
	}

	// Workflow + 2 workflow agents
	if _, err := tx.Exec(`
		INSERT INTO workflows (run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp, agent_count, duration_ms, total_tokens, status, workflow_name)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		WorkflowRunID, SessionClaudeID, "tc-c-workflow", "task-1", "verify()", `{"passed":true}`, "2026-11-10T10:05:10.000Z", 2, 4200, 9000, "completed", "verify-suite"); err != nil {
		return fmt.Errorf("insert workflow: %w", err)
	}
	for _, wa := range [][]any{
		{"wa-01", WorkflowRunID, SessionClaudeID, "worker", "Build package", "build", "compile", "claude-sonnet-4-6", "done", 1800, 4000, 3},
		{"wa-02", WorkflowRunID, SessionClaudeID, "verifier", "Run race detector", "test", "race-check", "claude-sonnet-4-6", "done", 2400, 5000, 5},
	} {
		if _, err := tx.Exec(`
			INSERT INTO workflow_agents (agent_id, run_id, session_id, agent_type, description, phase, label, model, state, duration_ms, tokens, tool_calls)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, wa...); err != nil {
			return fmt.Errorf("insert workflow_agent %v: %w", wa[0], err)
		}
	}

	// Summaries: 1 visible + 1 inactive
	for _, sum := range [][]any{
		{"sum-vis-01", SessionClaudeID, "2026-11-10T10:14:00.000Z", "claude", "Implemented read-only WAL store and tests.", "visible", 500, 120},
		{"sum-inact-02", SessionClaudeID, "2026-11-10T10:12:00.000Z", "claude", "Old superseded summary.", "inactive", 200, 40},
	} {
		if _, err := tx.Exec(`
			INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?)`, sum...); err != nil {
			return fmt.Errorf("insert summary %v: %w", sum[0], err)
		}
	}

	// Memories: 1 active with real markdown file on disk + 1 archived with missing file path.
	if _, err := tx.Exec(`
		INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		MemoryActiveID, SessionClaudeID, "obelisk", "msg-c-01", "msg-c-04", memFilePath, `[{"heading":"WAL Rules"}]`,
		"WAL read-only concurrency guidelines for Obelisk Go clients", "2026-11-10T10:16:00.000Z", nil, nil); err != nil {
		return fmt.Errorf("insert active memory: %w", err)
	}
	if _, err := tx.Exec(`
		INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		MemoryArchivedID, SessionCodexID, "obelisk", "msg-x-00", "msg-x-02", "/nonexistent/missing-memory.md", nil,
		"Legacy parser note archived after ADR 0007", "2026-11-09T09:00:00.000Z", "2026-11-10T10:20:00.000Z", "Superseded by ADR 0007"); err != nil {
		return fmt.Errorf("insert archived memory: %w", err)
	}

	if extendedMemorySchema {
		if _, err := tx.Exec(`
			INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, body, created_at, updated_at, deleted_at, deleted_reason, content_hash)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			MemoryInlineID, SessionCodexID, "obelisk", "msg-x-00", "msg-x-02", "/virtual/inline-sync.md", nil,
			"Inline sync-ready memory summary", "# Inline Sync Body\nStored directly in SQLite.", "2026-11-10T11:30:00.000Z", "2026-11-10T12:00:00.000Z", nil, nil, nil); err != nil {
			return fmt.Errorf("insert inline memory: %w", err)
		}
		if _, err := tx.Exec(`
			INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, body, created_at, updated_at, deleted_at, deleted_reason, content_hash)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			MemoryInlineHashedID, SessionPiID, "synth-lab", "msg-p-01", "msg-p-02", "/virtual/inline-hashed.md", nil,
			"Pre-hashed sync memory for synth-lab", "Pre-hashed body content", "2026-11-10T11:45:00.000Z", "2026-11-10T12:15:00.000Z", nil, nil, "customhash123"); err != nil {
			return fmt.Errorf("insert inline hashed memory: %w", err)
		}
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit fixture transaction: %w", err)
	}
	return nil
}
