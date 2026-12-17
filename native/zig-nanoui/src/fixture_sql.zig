// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Reusable real on-disk SQLite WAL fixture builder embedding the exact
//! Obelisk Core DDL (`packages/core/src/schema.sql`) and seeding multi-provider
//! canonical transcript records for headless store and NanoUI test suites.

const std = @import("std");

pub const c = struct {
    pub const sqlite3 = opaque {};
    pub const sqlite3_stmt = opaque {};
    pub const FILE = opaque {};

    pub const SQLITE_OK: c_int = 0;
    pub const SQLITE_ROW: c_int = 100;
    pub const SQLITE_DONE: c_int = 101;

    pub const SQLITE_OPEN_READONLY: c_int = 0x00000001;
    pub const SQLITE_OPEN_READWRITE: c_int = 0x00000002;
    pub const SQLITE_OPEN_CREATE: c_int = 0x00000004;
    pub const SQLITE_OPEN_NOMUTEX: c_int = 0x00008000;

    pub const Destructor = ?*align(1) const fn (?*anyopaque) callconv(.c) void;
    pub const SQLITE_STATIC: Destructor = null;

    pub const ExecCallback = ?*const fn (?*anyopaque, c_int, [*c][*c]u8, [*c][*c]u8) callconv(.c) c_int;

    pub extern "c" fn sqlite3_open_v2(
        filename: [*:0]const u8,
        ppDb: *?*sqlite3,
        flags: c_int,
        zVfs: ?[*:0]const u8,
    ) c_int;
    pub extern "c" fn sqlite3_close(db: *sqlite3) c_int;
    pub extern "c" fn sqlite3_exec(
        db: *sqlite3,
        sql: [*:0]const u8,
        callback: ExecCallback,
        arg: ?*anyopaque,
        errmsg: *?[*:0]u8,
    ) c_int;
    pub extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
    pub extern "c" fn sqlite3_prepare_v2(
        db: *sqlite3,
        zSql: [*]const u8,
        nByte: c_int,
        ppStmt: *?*sqlite3_stmt,
        pzTail: ?*[*]const u8,
    ) c_int;
    pub extern "c" fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_finalize(stmt: *sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_bind_text(
        stmt: *sqlite3_stmt,
        idx: c_int,
        val: [*]const u8,
        nByte: c_int,
        destructor: Destructor,
    ) c_int;
    pub extern "c" fn sqlite3_bind_null(stmt: *sqlite3_stmt, idx: c_int) c_int;
    pub extern "c" fn sqlite3_column_int64(stmt: *sqlite3_stmt, iCol: c_int) i64;
    pub extern "c" fn sqlite3_column_text(stmt: *sqlite3_stmt, iCol: c_int) ?[*:0]const u8;

    pub extern "c" fn fopen(pathname: [*:0]const u8, mode: [*:0]const u8) ?*FILE;
    pub extern "c" fn fwrite(ptr: [*]const u8, size: usize, nmemb: usize, stream: *FILE) usize;
    pub extern "c" fn fclose(stream: *FILE) c_int;
};

pub const FixtureError = error{
    OutOfMemory,
    SqliteOpenFailed,
    SqliteExecFailed,
    SqliteBindFailed,
    IoFailure,
};

pub const SeedOptions = struct {
    sync_memory_columns: bool = false,
};

pub const local_memory_filename = "memory-stage1-wal-contract.md";
pub const local_memory_markdown =
    "# Stage 1 WAL Read-Only Contract\n\n" ++
    "Always open the index with `SQLITE_OPEN_READONLY` and `PRAGMA query_only = ON` so the viewer never contends with the background indexer.\n";

/// Exact DDL copied verbatim from `packages/core/src/schema.sql` so all
/// tables, partial/expression indexes, FTS5 virtual tables, and content-sync
/// triggers behave identically to upstream Obelisk Core.
pub const core_schema_ddl: [:0]const u8 =
    \\CREATE TABLE IF NOT EXISTS sessions (
    \\  id TEXT PRIMARY KEY, title TEXT, project TEXT, project_path TEXT,
    \\  started_at TEXT, ended_at TEXT, git_branch TEXT, version TEXT,
    \\  message_count INTEGER DEFAULT 0, jsonl_path TEXT, source TEXT DEFAULT 'claude',
    \\  started_by TEXT);
    \\CREATE TABLE IF NOT EXISTS messages (
    \\  uuid TEXT PRIMARY KEY, session_id TEXT, type TEXT, parent_uuid TEXT,
    \\  timestamp TEXT, role TEXT, text TEXT, content_type TEXT,
    \\  is_meta INTEGER DEFAULT 0, visibility TEXT DEFAULT 'visible', model TEXT,
    \\  is_sidechain INTEGER DEFAULT 0, agent_id TEXT,
    \\  input_tokens INTEGER, output_tokens INTEGER,
    \\  cwd TEXT, skill TEXT, turn_duration_ms INTEGER,
    \\  source TEXT DEFAULT 'claude', harness_kind TEXT);
    \\CREATE TABLE IF NOT EXISTS tool_calls (
    \\  id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
    \\  name TEXT, presentation TEXT DEFAULT 'default', input_json TEXT, file_path TEXT);
    \\CREATE TABLE IF NOT EXISTS tool_results (
    \\  tool_use_id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
    \\  content TEXT, file_path TEXT, is_error INTEGER DEFAULT 0);
    \\CREATE TABLE IF NOT EXISTS subagents (
    \\  agent_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT,
    \\  agent_type TEXT, description TEXT, duration_ms INTEGER, total_tokens INTEGER);
    \\CREATE TABLE IF NOT EXISTS workflows (
    \\  run_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT, task_id TEXT,
    \\  script TEXT, result_json TEXT, timestamp TEXT, agent_count INTEGER DEFAULT 0,
    \\  duration_ms INTEGER, total_tokens INTEGER, status TEXT, workflow_name TEXT);
    \\CREATE TABLE IF NOT EXISTS workflow_agents (
    \\  agent_id TEXT PRIMARY KEY, run_id TEXT, session_id TEXT,
    \\  agent_type TEXT, description TEXT,
    \\  phase TEXT, label TEXT, model TEXT, state TEXT,
    \\  duration_ms INTEGER, tokens INTEGER, tool_calls INTEGER);
    \\CREATE TABLE IF NOT EXISTS index_state (
    \\  jsonl_path TEXT PRIMARY KEY, mtime REAL, lines_processed INTEGER, replay_required INTEGER NOT NULL DEFAULT 0, cursor TEXT);
    \\CREATE TABLE IF NOT EXISTS summaries (
    \\  id TEXT PRIMARY KEY, session_id TEXT, timestamp TEXT,
    \\  source TEXT, content TEXT, visibility TEXT DEFAULT 'visible',
    \\  input_tokens INTEGER, output_tokens INTEGER);
    \\CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
    \\  uuid UNINDEXED, session_id UNINDEXED, text, content=messages, content_rowid=rowid);
    \\CREATE TRIGGER IF NOT EXISTS messages_fts_ai AFTER INSERT ON messages BEGIN
    \\  INSERT INTO messages_fts(rowid, uuid, session_id, text)
    \\  VALUES (new.rowid, new.uuid, new.session_id, new.text);
    \\END;
    \\CREATE TRIGGER IF NOT EXISTS messages_fts_ad AFTER DELETE ON messages BEGIN
    \\  INSERT INTO messages_fts(messages_fts, rowid, uuid, session_id, text)
    \\  VALUES ('delete', old.rowid, old.uuid, old.session_id, old.text);
    \\END;
    \\CREATE TRIGGER IF NOT EXISTS messages_fts_au AFTER UPDATE ON messages BEGIN
    \\  INSERT INTO messages_fts(messages_fts, rowid, uuid, session_id, text)
    \\  VALUES ('delete', old.rowid, old.uuid, old.session_id, old.text);
    \\  INSERT INTO messages_fts(rowid, uuid, session_id, text)
    \\  VALUES (new.rowid, new.uuid, new.session_id, new.text);
    \\END;
    \\CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id);
    \\CREATE INDEX IF NOT EXISTS idx_messages_agent ON messages(agent_id);
    \\CREATE INDEX IF NOT EXISTS idx_messages_ts ON messages(session_id, timestamp);
    \\CREATE INDEX IF NOT EXISTS idx_messages_main_timeline
    \\  ON messages(session_id, timestamp, uuid)
    \\  WHERE agent_id IS NULL AND COALESCE(visibility, 'visible') = 'visible';
    \\CREATE INDEX IF NOT EXISTS idx_messages_time ON messages(timestamp);
    \\CREATE INDEX IF NOT EXISTS idx_sessions_source ON sessions(source);
    \\CREATE INDEX IF NOT EXISTS idx_sessions_catalogue_order
    \\  ON sessions(COALESCE(ended_at, started_at) DESC, id DESC);
    \\CREATE INDEX IF NOT EXISTS idx_sessions_project_start ON sessions(project, started_at);
    \\CREATE INDEX IF NOT EXISTS idx_messages_source ON messages(source);
    \\CREATE INDEX IF NOT EXISTS idx_messages_usage_day
    \\  ON messages(timestamp, COALESCE(source, 'claude'), input_tokens, output_tokens)
    \\  WHERE input_tokens IS NOT NULL OR output_tokens IS NOT NULL;
    \\CREATE INDEX IF NOT EXISTS idx_messages_turn_duration
    \\  ON messages(turn_duration_ms DESC, COALESCE(source, 'claude'))
    \\  WHERE turn_duration_ms IS NOT NULL;
    \\CREATE INDEX IF NOT EXISTS idx_tc_session_name ON tool_calls(session_id, name);
    \\CREATE INDEX IF NOT EXISTS idx_tc_message ON tool_calls(message_uuid);
    \\CREATE INDEX IF NOT EXISTS idx_tc_file ON tool_calls(file_path);
    \\CREATE INDEX IF NOT EXISTS idx_tr_session ON tool_results(session_id);
    \\CREATE INDEX IF NOT EXISTS idx_tr_message ON tool_results(message_uuid);
    \\CREATE INDEX IF NOT EXISTS idx_tr_failure_session ON tool_results(session_id)
    \\  WHERE is_error = 1 OR content LIKE 'Exit code %';
    \\CREATE INDEX IF NOT EXISTS idx_sa_session ON subagents(session_id);
    \\CREATE INDEX IF NOT EXISTS idx_wf_session ON workflows(session_id);
    \\CREATE INDEX IF NOT EXISTS idx_wa_run ON workflow_agents(run_id);
    \\CREATE INDEX IF NOT EXISTS idx_summaries_session ON summaries(session_id);
    \\CREATE TABLE IF NOT EXISTS memories (
    \\  id TEXT PRIMARY KEY, session_id TEXT, project TEXT,
    \\  message_start TEXT, message_end TEXT,
    \\  path TEXT, anchors TEXT, summary TEXT, created_at TEXT,
    \\  deleted_at TEXT, deleted_reason TEXT);
    \\CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
    \\  id UNINDEXED, path, summary,
    \\  content=memories, content_rowid=rowid,
    \\  tokenize='unicode61 remove_diacritics 1');
    \\CREATE TRIGGER IF NOT EXISTS memories_fts_ai AFTER INSERT ON memories BEGIN
    \\  INSERT INTO memories_fts(rowid, id, path, summary)
    \\  VALUES (new.rowid, new.id, new.path, new.summary);
    \\END;
    \\CREATE TRIGGER IF NOT EXISTS memories_fts_ad AFTER DELETE ON memories BEGIN
    \\  INSERT INTO memories_fts(memories_fts, rowid, id, path, summary)
    \\  VALUES ('delete', old.rowid, old.id, old.path, old.summary);
    \\END;
    \\CREATE TRIGGER IF NOT EXISTS memories_fts_au AFTER UPDATE ON memories BEGIN
    \\  INSERT INTO memories_fts(memories_fts, rowid, id, path, summary)
    \\  VALUES ('delete', old.rowid, old.id, old.path, old.summary);
    \\  INSERT INTO memories_fts(rowid, id, path, summary)
    \\  VALUES (new.rowid, new.id, new.path, new.summary);
    \\END;
    \\CREATE INDEX IF NOT EXISTS idx_memories_project ON memories(project);
    \\CREATE INDEX IF NOT EXISTS idx_memories_session ON memories(session_id);
    \\CREATE INDEX IF NOT EXISTS idx_memories_created ON memories(created_at);
;

/// Additive Stage 1 / Stage 3 sync-ready columns on `memories`.
pub const sync_memories_alter_ddl: [:0]const u8 =
    \\ALTER TABLE memories ADD COLUMN body TEXT;
    \\ALTER TABLE memories ADD COLUMN updated_at TEXT;
    \\ALTER TABLE memories ADD COLUMN content_hash TEXT;
;

pub const WritableDb = struct {
    db: ?*c.sqlite3,

    pub fn openWal(gpa: std.mem.Allocator, db_path: []const u8) FixtureError!WritableDb {
        const z_path = try gpa.dupeSentinel(u8, db_path, 0);
        defer gpa.free(z_path);

        var raw_db: ?*c.sqlite3 = null;
        const rc = c.sqlite3_open_v2(
            z_path.ptr,
            &raw_db,
            c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE | c.SQLITE_OPEN_NOMUTEX,
            null,
        );
        if (rc != c.SQLITE_OK or raw_db == null) {
            if (raw_db) |h| _ = c.sqlite3_close(h);
            return error.SqliteOpenFailed;
        }

        var self = WritableDb{ .db = raw_db };
        errdefer self.close();

        try self.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;");
        return self;
    }

    pub fn close(self: *WritableDb) void {
        if (self.db) |h| {
            _ = c.sqlite3_close(h);
            self.db = null;
        }
    }

    pub fn exec(self: *WritableDb, sql: [:0]const u8) FixtureError!void {
        const handle = self.db orelse return error.SqliteExecFailed;
        var err_msg: ?[*:0]u8 = null;
        const rc = c.sqlite3_exec(handle, sql.ptr, null, null, &err_msg);
        if (err_msg) |m| {
            c.sqlite3_free(@ptrCast(m));
        }
        if (rc != c.SQLITE_OK) {
            return error.SqliteExecFailed;
        }
    }

    pub fn execDynamic(self: *WritableDb, gpa: std.mem.Allocator, sql: []const u8) FixtureError!void {
        const z_sql = try gpa.dupeSentinel(u8, sql, 0);
        defer gpa.free(z_sql);
        try self.exec(z_sql);
    }

    pub fn installSchema(self: *WritableDb, sync_memory_columns: bool) FixtureError!void {
        try self.exec(core_schema_ddl);
        if (sync_memory_columns) {
            try self.exec(sync_memories_alter_ddl);
        }
    }
};

fn writeCFile(gpa: std.mem.Allocator, path: []const u8, content: []const u8) FixtureError!void {
    const z_path = try gpa.dupeSentinel(u8, path, 0);
    defer gpa.free(z_path);

    const fp = c.fopen(z_path.ptr, "wb") orelse return error.IoFailure;
    defer _ = c.fclose(fp);

    if (content.len > 0) {
        const written = c.fwrite(content.ptr, 1, content.len, fp);
        if (written != content.len) return error.IoFailure;
    }
}

/// Creates a real on-disk WAL-mode SQLite database at `db_path`, installs the
/// exact Obelisk `schema.sql` DDL (and optional Stage 1/3 sync-ready memory
/// columns), writes a sibling local markdown memory file in `dirname(db_path)`,
/// and seeds realistic canonical multi-provider records across `claude`,
/// `codex`, `pi`, `antigravity`, `omp`, and `opencode`.
pub fn createSeededFixtureDb(
    gpa: std.mem.Allocator,
    db_path: []const u8,
    options: SeedOptions,
) FixtureError!void {
    const dir_path = std.fs.path.dirname(db_path) orelse ".";
    const local_md_path = try std.fs.path.join(gpa, &.{ dir_path, local_memory_filename });
    defer gpa.free(local_md_path);

    try writeCFile(gpa, local_md_path, local_memory_markdown);

    var wdb = try WritableDb.openWal(gpa, db_path);
    defer wdb.close();

    try wdb.installSchema(options.sync_memory_columns);

    try wdb.exec(seeded_transcripts_sql);
    try insertSeededMemories(&wdb, gpa, local_md_path, options.sync_memory_columns);
}

fn bindTextOrNull(stmt: *c.sqlite3_stmt, idx: c_int, val: ?[]const u8) FixtureError!void {
    const rc = if (val) |s|
        c.sqlite3_bind_text(stmt, idx, s.ptr, @intCast(s.len), c.SQLITE_STATIC)
    else
        c.sqlite3_bind_null(stmt, idx);
    if (rc != c.SQLITE_OK) return error.SqliteBindFailed;
}

const MemorySeedRow = struct {
    id: []const u8,
    session_id: ?[]const u8,
    project: ?[]const u8,
    message_start: ?[]const u8,
    message_end: ?[]const u8,
    path: ?[]const u8,
    anchors: ?[]const u8,
    summary: []const u8,
    created_at: []const u8,
    deleted_at: ?[]const u8 = null,
    deleted_reason: ?[]const u8 = null,
    body: ?[]const u8 = null,
    updated_at: ?[]const u8 = null,
    content_hash: ?[]const u8 = null,
};

fn insertSeededMemories(
    wdb: *WritableDb,
    gpa: std.mem.Allocator,
    local_md_path: []const u8,
    sync_memory_columns: bool,
) FixtureError!void {
    _ = gpa;
    const handle = wdb.db orelse return error.SqliteExecFailed;

    const sql: [:0]const u8 = if (sync_memory_columns)
        \\INSERT INTO memories (
        \\  id, session_id, project, message_start, message_end,
        \\  path, anchors, summary, created_at, deleted_at, deleted_reason,
        \\  body, updated_at, content_hash
        \\) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14);
    else
        \\INSERT INTO memories (
        \\  id, session_id, project, message_start, message_end,
        \\  path, anchors, summary, created_at, deleted_at, deleted_reason
        \\) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11);
    ;

    var rows_buf: [4]MemorySeedRow = undefined;
    var row_count: usize = 3;

    // 1. Local markdown file memory (tests `.local_file` when inline `body` is absent or null).
    rows_buf[0] = .{
        .id = "mem-local-wal",
        .session_id = "sess-claude-stage1",
        .project = "obelisk",
        .message_start = "msg-claude-1",
        .message_end = "msg-claude-6",
        .path = local_md_path,
        .anchors = "[\"native/zig-nanoui/src/store.zig\"]",
        .summary = "Stage 1 SQLite WAL read-only pragma contract and busy_timeout tuning",
        .created_at = "2026-12-17T09:16:00Z",
        .body = null,
        .updated_at = "2026-12-17T09:20:00Z",
        .content_hash = "sha256:1b4f0e9851971998e732078544c96b36",
    };

    // 2. Missing-remote-path memory: in stock schema falls back to `summary` (`.summary_fallback`);
    // in sync-ready schema prefers inline `body` column (`.inline_column`).
    rows_buf[1] = .{
        .id = "mem-remote-adr0007",
        .session_id = "sess-codex-fts",
        .project = "obelisk",
        .message_start = "msg-codex-1",
        .message_end = "msg-codex-2",
        .path = "/Users/remote-laptop/.obelisk/memories/missing-local-adr0007.md",
        .anchors = "[\"docs/adr/0007-canonical-transcript-session-detail-seam.md\"]",
        .summary = "ADR 0007 canonical transcript seam forbids provider switches in session detail",
        .created_at = "2026-12-17T08:35:00Z",
        .body = "# Synced ADR 0007 Seam Contract\n\nSession detail assembly operates purely on canonical records without provider branching.\n",
        .updated_at = "2026-12-17T10:30:00Z",
        .content_hash = "sha256:9f86d081884c7d659a2feaa0c55ad015",
    };

    // 3. Tombstoned memory (`deleted_at != NULL`), hidden by default and surfaced with `include_deleted`.
    rows_buf[2] = .{
        .id = "mem-tombstoned-draft",
        .session_id = "sess-pi-branch",
        .project = "pi-mono",
        .message_start = "msg-pi-1",
        .message_end = "msg-pi-3",
        .path = "/Users/remote-laptop/.obelisk/memories/superseded-draft.md",
        .anchors = null,
        .summary = "Superseded Pi branch indexing prototype notes",
        .created_at = "2026-12-17T07:50:00Z",
        .deleted_at = "2026-12-17T09:45:00Z",
        .deleted_reason = "Superseded by ADR 0007 visibility contract",
        .body = "# Archived Pi Draft\n\nRetained as tombstone for cross-device sync convergence.\n",
        .updated_at = "2026-12-17T09:45:00Z",
        .content_hash = "sha256:60303ae22b998861bce3b28f33eec1be",
    };

    if (sync_memory_columns) {
        // 4. Pathless sync-native memory (`path IS NULL`, inline `body` populated).
        rows_buf[3] = .{
            .id = "mem-sync-pathless",
            .session_id = "sess-antigravity-subagent",
            .project = "obelisk",
            .message_start = "msg-agy-1",
            .message_end = "msg-agy-2",
            .path = null,
            .anchors = "[\"native/zig-nanoui/src/types.zig\"]",
            .summary = "Cross-device sync-ready memory record with null local path",
            .created_at = "2026-12-17T10:00:00Z",
            .body = "# Cross-Device Synced Memory\n\nSynced inline via `(id, body, updated_at, deleted_at)` with no local file path.\n",
            .updated_at = "2026-12-17T11:00:00Z",
            .content_hash = "sha256:4b227777d4dd1fc61c6f884f48641d02",
        };
        row_count = 4;
    }

    for (rows_buf[0..row_count]) |row| {
        var stmt: ?*c.sqlite3_stmt = null;
        if (c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null) != c.SQLITE_OK or stmt == null) {
            return error.SqliteExecFailed;
        }
        const s = stmt.?;
        defer _ = c.sqlite3_finalize(s);

        try bindTextOrNull(s, 1, row.id);
        try bindTextOrNull(s, 2, row.session_id);
        try bindTextOrNull(s, 3, row.project);
        try bindTextOrNull(s, 4, row.message_start);
        try bindTextOrNull(s, 5, row.message_end);
        try bindTextOrNull(s, 6, row.path);
        try bindTextOrNull(s, 7, row.anchors);
        try bindTextOrNull(s, 8, row.summary);
        try bindTextOrNull(s, 9, row.created_at);
        try bindTextOrNull(s, 10, row.deleted_at);
        try bindTextOrNull(s, 11, row.deleted_reason);
        if (sync_memory_columns) {
            try bindTextOrNull(s, 12, row.body);
            try bindTextOrNull(s, 13, row.updated_at);
            try bindTextOrNull(s, 14, row.content_hash);
        }

        if (c.sqlite3_step(s) != c.SQLITE_DONE) {
            return error.SqliteExecFailed;
        }
    }
}

const seeded_transcripts_sql: [:0]const u8 =
    \\BEGIN TRANSACTION;
    \\
    \\-- Heartbeat & build state markers
    \\INSERT INTO index_state (jsonl_path, mtime, lines_processed, replay_required, cursor) VALUES
    \\  ('__app_heartbeat__', 1765972800.5, 0, 0, NULL),
    \\  ('__app_last_successful_build__', 1765972790.25, 0, 0, NULL),
    \\  ('__claude_canonical_transcript_v1__', 1765972790.0, 0, 0, NULL),
    \\  ('__codex_canonical_transcript_v1__', 1765972790.0, 0, 0, NULL),
    \\  ('__pi_canonical_transcript_v1__', 1765972790.0, 0, 0, NULL);
    \\
    \\-- Multi-provider canonical sessions (claude, codex, pi, antigravity, omp, opencode + null-source + quiet)
    \\INSERT INTO sessions (
    \\  id, title, project, project_path, started_at, ended_at,
    \\  git_branch, version, message_count, jsonl_path, source, started_by
    \\) VALUES
    \\  ('sess-claude-stage1', 'Audit SQLite WAL pragmas and ADR 0007 projection', 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-17T09:00:00Z', '2026-12-17T09:15:00Z', 'feat/zig-nanoui', '1.0.24', 7,
    \\   '/Users/dev/.claude/projects/obelisk/sess-claude-stage1.jsonl', 'claude', NULL),
    \\  ('sess-codex-fts', 'Implement FTS5 safe token quoting for zig-nanoui', 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-17T08:00:00Z', '2026-12-17T08:30:00Z', 'main', '0.42.0', 3,
    \\   '/Users/dev/.codex/sessions/sess-codex-fts.jsonl', 'codex', NULL),
    \\  ('sess-pi-branch', 'Explore Pi tree branch supersession', 'pi-mono', '/Users/dev/pi-mono',
    \\   '2026-12-17T07:00:00Z', '2026-12-17T07:45:00Z', 'branch-leaf', '0.19.2', 3,
    \\   '/Users/dev/.pi/agent/sessions/sess-pi-branch.jsonl', 'pi', NULL),
    \\  ('sess-antigravity-subagent', 'Design sync-ready memories contract', 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-17T08:45:00Z', NULL, 'feat/memories-sync', '2.4.0', 3,
    \\   '/Users/dev/.gemini/antigravity/sess-antigravity-subagent.jsonl', 'antigravity', NULL),
    \\  ('agent-omp-child-1', 'OMP child agent standalone session', 'omp-runtime', '/Users/dev/omp-runtime',
    \\   '2026-12-17T05:00:00Z', '2026-12-17T05:20:00Z', 'main', '0.9.1', 2,
    \\   '/Users/dev/.omp/sessions/agent-omp-child-1.jsonl', 'omp', 'agent'),
    \\  ('sess-opencode-audit', 'Profile 120fps virtualized list memory ceiling', 'nanoui-bench', '/Users/dev/nanoui-bench',
    \\   '2026-12-17T04:00:00Z', '2026-12-17T04:10:00Z', 'perf/120fps', '0.3.8', 2,
    \\   '/Users/dev/.local/share/opencode/sess-opencode-audit.json', 'opencode', NULL),
    \\  ('sess-claude-legacy-null', 'Legacy pre-source Claude transcript', 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-16T20:00:00Z', '2026-12-16T20:05:00Z', 'main', '0.9.0', 1,
    \\   '/Users/dev/.claude/projects/obelisk/legacy.jsonl', NULL, NULL),
    \\  ('sess-claude-quiet-empty', '', 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-16T19:00:00Z', '2026-12-16T19:01:00Z', 'main', '1.0.24', 1,
    \\   '/Users/dev/.claude/projects/obelisk/quiet-empty.jsonl', 'claude', NULL),
    \\  ('sess-codex-quiet-null', NULL, 'obelisk', '/Users/dev/obelisk',
    \\   '2026-12-16T18:00:00Z', '2026-12-16T18:01:00Z', 'main', '0.42.0', 1,
    \\   '/Users/dev/.codex/sessions/quiet-null.jsonl', 'codex', NULL);
    \\
    \\-- 1. sess-claude-stage1 messages: sequential thinking, merged tool_use, Edit diff, Bash command,
    \\--    subagent, workflow, skill_instructions, meta message, hidden message, and subagent sidechain
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-claude-1', 'sess-claude-stage1', 'user', NULL, '2026-12-17T09:00:01Z', 'user',
    \\   'Audit the Stage 1 SQLite WAL pragmas and verify ADR 0007 canonical session detail assembly.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-2a', 'sess-claude-stage1', 'assistant', 'msg-claude-1', '2026-12-17T09:00:02Z', 'assistant',
    \\   'Checking read-only WAL connection pragmas first.', 'thinking',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-2b', 'sess-claude-stage1', 'assistant', 'msg-claude-2a', '2026-12-17T09:00:03Z', 'assistant',
    \\   'Next I will patch store.zig and run the verification suite.', 'thinking',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-3', 'sess-claude-stage1', 'assistant', 'msg-claude-2b', '2026-12-17T09:00:04Z', 'assistant',
    \\   'I will update the WAL pragma configuration and run the verification checks.', 'text',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 1200, 340, '/Users/dev/obelisk', NULL, 4200, 'claude', NULL),
    \\  ('msg-claude-4', 'sess-claude-stage1', 'assistant', 'msg-claude-3', '2026-12-17T09:00:05Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 800, 190, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-4r', 'sess-claude-stage1', 'user', 'msg-claude-4', '2026-12-17T09:00:06Z', 'user',
    \\   'Updated native/zig-nanoui/src/store.zig', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-5', 'sess-claude-stage1', 'assistant', 'msg-claude-4r', '2026-12-17T09:00:07Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 950, 210, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-5r', 'sess-claude-stage1', 'user', 'msg-claude-5', '2026-12-17T09:00:08Z', 'user',
    \\   'All 24 store tests passed.', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-user-2', 'sess-claude-stage1', 'user', 'msg-claude-5r', '2026-12-17T09:00:59Z', 'user',
    \\   'Run the adapter-review skill and execute the stage1-gate workflow.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-skill-call', 'sess-claude-stage1', 'assistant', 'msg-claude-user-2', '2026-12-17T09:01:00Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 400, 60, '/Users/dev/obelisk', 'adapter-review', NULL, 'claude', NULL),
    \\  ('msg-claude-skill-res', 'sess-claude-stage1', 'user', 'msg-claude-skill-call', '2026-12-17T09:01:01Z', 'user',
    \\   'Launching skill: adapter-review', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-skill-md', 'sess-claude-stage1', 'user', 'msg-claude-skill-res', '2026-12-17T09:01:02Z', 'user',
    \\   '# Adapter Review Skill' || char(10) || 'Verify ADR 0007 canonical round-trip invariants.', 'skill_instructions',
    \\   1, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', 'adapter-review', NULL, 'claude', 'skill_instructions'),
    \\  ('msg-claude-after-skill-tu', 'sess-claude-stage1', 'assistant', 'msg-claude-skill-md', '2026-12-17T09:01:03Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 500, 95, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-after-skill-tr', 'sess-claude-stage1', 'user', 'msg-claude-after-skill-tu', '2026-12-17T09:01:04Z', 'user',
    \\   'Workflow gate green', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-claude-meta', 'sess-claude-stage1', 'system', 'msg-claude-after-skill-tr', '2026-12-17T09:02:00Z', 'system',
    \\   'Context window checkpoint recorded META_ONLY_SENTINEL_TOKEN_Q71', 'text',
    \\   1, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', 'compaction'),
    \\  ('msg-claude-hidden', 'sess-claude-stage1', 'system', 'msg-claude-meta', '2026-12-17T09:02:01Z', 'system',
    \\   'Transport envelope HIDDEN_ONLY_SENTINEL_TOKEN_W82', 'text',
    \\   0, 'hidden', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', 'environment_context'),
    \\  ('msg-claude-6', 'sess-claude-stage1', 'assistant', 'msg-claude-meta', '2026-12-17T09:03:00Z', 'assistant',
    \\   'SQLite WAL pragmas (busy_timeout=250, cache_size=-16000, temp_store=MEMORY, mmap_size) and ADR 0007 projection are verified.', 'text',
    \\   0, 'visible', 'claude-opus-4-6', 0, NULL, 1100, 260, '/Users/dev/obelisk', NULL, 3100, 'claude', NULL),
    \\  -- Sidechain messages belonging to subagent `agent-claude-verifier` (excluded from main session timeline)
    \\  ('msg-sa-claude-1', 'sess-claude-stage1', 'user', NULL, '2026-12-17T09:00:07Z', 'user',
    \\   'Verify pragma values on read-only connection SIDECHAIN_ONLY_TOKEN_S63', 'text',
    \\   0, 'visible', NULL, 1, 'agent-claude-verifier', NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-sa-claude-2', 'sess-claude-stage1', 'assistant', 'msg-sa-claude-1', '2026-12-17T09:00:08Z', 'assistant',
    \\   'Running pragma inspection in subagent.', 'text',
    \\   0, 'visible', 'claude-sonnet-4-6', 1, 'agent-claude-verifier', 300, 90, '/Users/dev/obelisk', NULL, 950, 'claude', NULL),
    \\  ('msg-sa-claude-3', 'sess-claude-stage1', 'assistant', 'msg-sa-claude-2', '2026-12-17T09:00:09Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-sonnet-4-6', 1, 'agent-claude-verifier', 200, 60, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-sa-claude-3r', 'sess-claude-stage1', 'user', 'msg-sa-claude-3', '2026-12-17T09:00:10Z', 'user',
    \\   'journal_mode=wal', 'tool_result',
    \\   0, 'visible', NULL, 1, 'agent-claude-verifier', NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL),
    \\  ('msg-sa-claude-hidden', 'sess-claude-stage1', 'system', 'msg-sa-claude-3r', '2026-12-17T09:00:11Z', 'system',
    \\   'Hidden subagent transport envelope', 'text',
    \\   0, 'hidden', NULL, 1, 'agent-claude-verifier', NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'claude', NULL);
    \\
    \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path) VALUES
    \\  ('tc-claude-edit', 'msg-claude-4', 'sess-claude-stage1', 'Edit', 'default',
    \\   '{"file_path":"native/zig-nanoui/src/store.zig","old_string":"const busy_ms = 0;\nconst cache_kib = -2000;\nreturn ok;","new_string":"const busy_ms = 250;\nconst cache_kib = -16000;\nconst temp_mem = true;\nreturn ok;"}',
    \\   'native/zig-nanoui/src/store.zig'),
    \\  ('tc-claude-bash', 'msg-claude-5', 'sess-claude-stage1', 'Bash', 'default',
    \\   '{"command":"zig build test --summary all","description":"Run headless Zig store tests"}',
    \\   NULL),
    \\  ('tc-claude-agent', 'msg-claude-5', 'sess-claude-stage1', 'Agent', 'default',
    \\   '{"description":"Verify read-only pragmas","subagent_type":"verifier"}',
    \\   NULL),
    \\  ('tc-claude-skill', 'msg-claude-skill-call', 'sess-claude-stage1', 'Skill', 'skill',
    \\   '{"skill":"adapter-review"}',
    \\   NULL),
    \\  ('tc-claude-workflow', 'msg-claude-after-skill-tu', 'sess-claude-stage1', 'WorkflowRun', 'default',
    \\   '{"workflow":"stage1-gate"}',
    \\   NULL),
    \\  ('tc-sa-claude-bash', 'msg-sa-claude-3', 'sess-claude-stage1', 'Bash', 'default',
    \\   '{"command":"sqlite3 obelisk.sqlite \"PRAGMA journal_mode;\""}',
    \\   NULL);
    \\
    \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error) VALUES
    \\  ('tc-claude-edit', 'msg-claude-4r', 'sess-claude-stage1', 'Edited native/zig-nanoui/src/store.zig (+3 -2)', 'native/zig-nanoui/src/store.zig', 0),
    \\  ('tc-claude-bash', 'msg-claude-5r', 'sess-claude-stage1', 'Build Summary: 3/3 steps succeeded; 24/24 tests passed', NULL, 0),
    \\  ('tc-claude-agent', 'msg-claude-5r', 'sess-claude-stage1', 'Subagent verified WAL read-only mode', NULL, 0),
    \\  ('tc-claude-skill', 'msg-claude-skill-res', 'sess-claude-stage1', 'Launching skill: adapter-review', NULL, 0),
    \\  ('tc-claude-workflow', 'msg-claude-after-skill-tr', 'sess-claude-stage1', 'Workflow stage1-gate succeeded', NULL, 0),
    \\  ('tc-sa-claude-bash', 'msg-sa-claude-3r', 'sess-claude-stage1', 'wal', NULL, 0);
    \\
    \\INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens) VALUES
    \\  ('agent-claude-verifier', 'sess-claude-stage1', 'tc-claude-agent', 'verifier', 'Verify read-only WAL pragmas', 1840, 1450);
    \\
    \\INSERT INTO workflows (run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp, agent_count, duration_ms, total_tokens, status, workflow_name) VALUES
    \\  ('wf-stage1-gate', 'sess-claude-stage1', 'tc-claude-workflow', 'task-gate-1', 'verify && bench', '{"ok":true}', '2026-12-17T09:01:03Z', 2, 3420, 2980, 'completed', 'stage1-gate');
    \\
    \\INSERT INTO workflow_agents (agent_id, run_id, session_id, agent_type, description, phase, label, model, state, duration_ms, tokens, tool_calls) VALUES
    \\  ('wa-gate-1', 'wf-stage1-gate', 'sess-claude-stage1', 'checker', 'Schema check', 'verify', 'schema-checker', 'claude-sonnet-4-6', 'completed', 1200, 1180, 3),
    \\  ('wa-gate-2', 'wf-stage1-gate', 'sess-claude-stage1', 'bencher', 'Frame budget check', 'bench', 'frame-bencher', 'claude-sonnet-4-6', 'completed', 2220, 1800, 4);
    \\
    \\INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens) VALUES
    \\  ('sum-claude-visible', 'sess-claude-stage1', '2026-12-17T09:15:00Z', 'claude', 'Verified WAL read-only pragmas and ADR 0007 projection.', 'visible', 512, 96),
    \\  ('sum-claude-hidden', 'sess-claude-stage1', '2026-12-17T09:15:01Z', 'claude', 'Hidden internal checkpoint summary.', 'hidden', 120, 20);
    \\
    \\-- 2. sess-codex-fts: parent-linked thinking with identical timestamps + hyphen/colon searchable tokens
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-codex-1', 'sess-codex-fts', 'user', NULL, '2026-12-17T08:00:05Z', 'user',
    \\   'Ensure zig-nanoui handles foo:bar punctuation and unbalanced quotes in messages_fts.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'codex', NULL),
    \\  ('msg-codex-2', 'sess-codex-fts', 'assistant', 'msg-codex-1', '2026-12-17T08:00:10Z', 'assistant',
    \\   'Implemented buildSafeFtsQuery token quoting for zig-nanoui and foo:bar syntax resilience.', 'text',
    \\   0, 'visible', 'gpt-5-codex', 0, NULL, 940, 280, '/Users/dev/obelisk', NULL, 2500, 'codex', NULL),
    \\  ('msg-codex-2:think-1', 'sess-codex-fts', 'assistant', 'msg-codex-2', '2026-12-17T08:00:10Z', 'assistant',
    \\   'Raw FTS5 treats hyphens and colons as column operators.', 'thinking',
    \\   0, 'visible', 'gpt-5-codex', 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'codex', NULL),
    \\  ('msg-codex-2:think-2', 'sess-codex-fts', 'assistant', 'msg-codex-2', '2026-12-17T08:00:10Z', 'assistant',
    \\   'Quoting individual UTF-8 word tokens guarantees safe fallback.', 'thinking',
    \\   0, 'visible', 'gpt-5-codex', 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'codex', NULL);
    \\
    \\-- 3. sess-pi-branch: Pi branch supersession (`visibility = 'inactive'` excluded from timeline and FTS)
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-pi-1', 'sess-pi-branch', 'user', NULL, '2026-12-17T07:00:01Z', 'user',
    \\   'Compare tree branch leaf compaction strategies in Pi.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/pi-mono', NULL, NULL, 'pi', NULL),
    \\  ('msg-pi-abandoned', 'sess-pi-branch', 'assistant', 'msg-pi-1', '2026-12-17T07:00:02Z', 'assistant',
    \\   'Abandoned branch hypothesis INACTIVE_SUPERSEDED_SENTINEL_TOKEN_P54', 'text',
    \\   0, 'inactive', 'claude-sonnet-4-6', 0, NULL, 700, 150, '/Users/dev/pi-mono', NULL, 1800, 'pi', NULL),
    \\  ('msg-pi-3', 'sess-pi-branch', 'assistant', 'msg-pi-1', '2026-12-17T07:05:00Z', 'assistant',
    \\   'Active leaf keeps current branch visible while marking superseded branches inactive.', 'text',
    \\   0, 'visible', 'claude-sonnet-4-6', 0, NULL, 820, 210, '/Users/dev/pi-mono', NULL, 2100, 'pi', NULL);
    \\
    \\INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens) VALUES
    \\  ('sum-pi-active', 'sess-pi-branch', '2026-12-17T07:45:00Z', 'pi', 'Active Pi leaf summary.', 'visible', 300, 60),
    \\  ('sum-pi-inactive', 'sess-pi-branch', '2026-12-17T07:01:00Z', 'pi', 'Superseded Pi branch summary.', 'inactive', 250, 50);
    \\
    \\-- 4. sess-antigravity-subagent: ADR 0010 query-time subagent `total_tokens` derivation when stored NULL
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-agy-1', 'sess-antigravity-subagent', 'user', NULL, '2026-12-17T08:45:01Z', 'user',
    \\   'Delegate memory schema sync check to an incremental subagent.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'antigravity', NULL),
    \\  ('msg-agy-2', 'sess-antigravity-subagent', 'assistant', 'msg-agy-1', '2026-12-17T08:45:02Z', 'assistant',
    \\   'Delegating schema audit to subagent.', 'text',
    \\   0, 'visible', 'gemini-3-pro', 0, NULL, 610, 140, '/Users/dev/obelisk', NULL, 1900, 'antigravity', NULL),
    \\  ('msg-agy-3', 'sess-antigravity-subagent', 'assistant', 'msg-agy-2', '2026-12-17T08:45:03Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'gemini-3-pro', 0, NULL, 300, 80, '/Users/dev/obelisk', NULL, NULL, 'antigravity', NULL),
    \\  ('msg-agy-3r', 'sess-antigravity-subagent', 'user', 'msg-agy-3', '2026-12-17T08:45:09Z', 'user',
    \\   'Subagent completed sync contract audit.', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/obelisk', NULL, NULL, 'antigravity', NULL),
    \\  ('msg-sa-agy-1', 'sess-antigravity-subagent', 'assistant', NULL, '2026-12-17T08:45:04Z', 'assistant',
    \\   'Step 1 of incremental subagent execution.', 'text',
    \\   0, 'visible', 'gemini-3-pro', 1, 'agent-agy-derive', 320, 80, '/Users/dev/obelisk', NULL, 700, 'antigravity', NULL),
    \\  ('msg-sa-agy-2', 'sess-antigravity-subagent', 'assistant', 'msg-sa-agy-1', '2026-12-17T08:45:06Z', 'assistant',
    \\   'Step 2 confirming id, body, updated_at, deleted_at contract.', 'text',
    \\   0, 'visible', 'gemini-3-pro', 1, 'agent-agy-derive', 150, 50, '/Users/dev/obelisk', NULL, 800, 'antigravity', NULL);
    \\
    \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path) VALUES
    \\  ('tc-agy-subagent', 'msg-agy-3', 'sess-antigravity-subagent', 'invoke_subagent', 'default',
    \\   '{"agent":"schema-auditor","task":"Verify sync-ready memory columns"}', NULL);
    \\
    \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error) VALUES
    \\  ('tc-agy-subagent', 'msg-agy-3r', 'sess-antigravity-subagent', 'Confirmed sync-ready memory fields.', NULL, 0);
    \\
    \\INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens) VALUES
    \\  ('agent-agy-derive', 'sess-antigravity-subagent', 'tc-agy-subagent', 'schema-auditor', 'Audit sync-ready memory columns', 1500, NULL);
    \\
    \\-- 5. agent-omp-child-1: child session whose `agent_id == session_id` (included on its own detail page!)
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-omp-1', 'agent-omp-child-1', 'user', NULL, '2026-12-17T05:00:01Z', 'user',
    \\   'Execute OMP child task as a first-class session.', 'text',
    \\   0, 'visible', NULL, 1, 'agent-omp-child-1', NULL, NULL, '/Users/dev/omp-runtime', NULL, NULL, 'omp', NULL),
    \\  ('msg-omp-2', 'agent-omp-child-1', 'assistant', 'msg-omp-1', '2026-12-17T05:00:04Z', 'assistant',
    \\   'Completed first-class OMP child session work.', 'text',
    \\   0, 'visible', 'claude-sonnet-4-6', 1, 'agent-omp-child-1', 410, 115, '/Users/dev/omp-runtime', NULL, 1300, 'omp', NULL);
    \\
    \\-- 6. sess-opencode-audit: non-alphabetical tool calls verifying `tc.rowid` insertion order over `(session_id, name)` index
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
    \\  cwd, skill, turn_duration_ms, source, harness_kind
    \\) VALUES
    \\  ('msg-oc-1', 'sess-opencode-audit', 'user', NULL, '2026-12-17T04:00:01Z', 'user',
    \\   'Profile 120fps virtualized list allocations.', 'text',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/nanoui-bench', NULL, NULL, 'opencode', NULL),
    \\  ('msg-oc-2', 'sess-opencode-audit', 'assistant', 'msg-oc-1', '2026-12-17T04:00:02Z', 'assistant',
    \\   'Running three profiling tools in strict pipeline order.', 'text',
    \\   0, 'visible', 'claude-sonnet-4-6', 0, NULL, 520, 140, '/Users/dev/nanoui-bench', NULL, 1600, 'opencode', NULL),
    \\  ('msg-oc-3', 'sess-opencode-audit', 'assistant', 'msg-oc-2', '2026-12-17T04:00:03Z', 'assistant',
    \\   NULL, 'tool_use',
    \\   0, 'visible', 'claude-sonnet-4-6', 0, NULL, 300, 90, '/Users/dev/nanoui-bench', NULL, NULL, 'opencode', NULL),
    \\  ('msg-oc-3r', 'sess-opencode-audit', 'user', 'msg-oc-3', '2026-12-17T04:00:04Z', 'user',
    \\   'Tool pipeline outputs collected', 'tool_result',
    \\   0, 'visible', NULL, 0, NULL, NULL, NULL, '/Users/dev/nanoui-bench', NULL, NULL, 'opencode', NULL);
    \\
    \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path) VALUES
    \\  ('tc-oc-first', 'msg-oc-3', 'sess-opencode-audit', 'ZebraProfiler', 'default', '{"command":"zebra-prof --capture"}', NULL),
    \\  ('tc-oc-second', 'msg-oc-3', 'sess-opencode-audit', 'AlphaSampler', 'default', '{"command":"alpha-sample --frames 120"}', NULL),
    \\  ('tc-oc-third', 'msg-oc-3', 'sess-opencode-audit', 'MiddleReport', 'default', '{"file_path":"bench/report.txt"}', 'bench/report.txt');
    \\
    \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error) VALUES
    \\  ('tc-oc-first', 'msg-oc-3r', 'sess-opencode-audit', 'Captured 120 frames at 0.4ms median', NULL, 0),
    \\  ('tc-oc-second', 'msg-oc-3r', 'sess-opencode-audit', 'Zero heap growth during steady scroll', NULL, 0),
    \\  ('tc-oc-third', 'msg-oc-3r', 'sess-opencode-audit', 'Exit code 1: threshold check warning', 'bench/report.txt', 1);
    \\
    \\-- 7. Legacy null-source & quiet untitled sessions
    \\INSERT INTO messages (
    \\  uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
    \\  is_meta, visibility, source
    \\) VALUES
    \\  ('msg-legacy-1', 'sess-claude-legacy-null', 'user', NULL, '2026-12-16T20:00:01Z', 'user',
    \\   'Legacy transcript with null source column.', 'text', 0, 'visible', NULL),
    \\  ('msg-quiet-1', 'sess-claude-quiet-empty', 'user', NULL, '2026-12-16T19:00:01Z', 'user',
    \\   'Untitled empty-string session prompt.', 'text', 0, 'visible', 'claude'),
    \\  ('msg-quiet-2', 'sess-codex-quiet-null', 'user', NULL, '2026-12-16T18:00:01Z', 'user',
    \\   'Untitled null-title session prompt.', 'text', 0, 'visible', 'codex');
    \\
    \\COMMIT;
;

/// Resolves the canonical absolute path of an isolated `std.testing.TmpDir`
/// under `.zig-cache/tmp/<sub_path>` without ever touching `/tmp`.
pub fn tmpDirPathAlloc(gpa: std.mem.Allocator, tmp: *const std.testing.TmpDir) ![]u8 {
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(std.testing.io, &buf);
    return gpa.dupe(u8, buf[0..len]);
}

test "createSeededFixtureDb writes real WAL SQLite database and fires FTS5 triggers" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const stock_db = try std.fs.path.join(gpa, &.{ dir_abs, "stock.sqlite" });
    defer gpa.free(stock_db);
    try createSeededFixtureDb(gpa, stock_db, .{ .sync_memory_columns = false });

    const sync_db = try std.fs.path.join(gpa, &.{ dir_abs, "sync.sqlite" });
    defer gpa.free(sync_db);
    try createSeededFixtureDb(gpa, sync_db, .{ .sync_memory_columns = true });

    const z_path = try gpa.dupeSentinel(u8, sync_db, 0);
    defer gpa.free(z_path);

    var raw: ?*c.sqlite3 = null;
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_open_v2(z_path.ptr, &raw, c.SQLITE_OPEN_READONLY, null));
    defer if (raw) |h| {
        _ = c.sqlite3_close(h);
    };

    var stmt: ?*c.sqlite3_stmt = null;
    const check_sql = "SELECT (SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH '\"nanoui\"'), (SELECT COUNT(*) FROM memories_fts WHERE memories_fts MATCH '\"canonical\"');";
    try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(raw.?, check_sql.ptr, @intCast(check_sql.len), &stmt, null));
    defer if (stmt) |s| {
        _ = c.sqlite3_finalize(s);
    };

    try std.testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(stmt.?));
    try std.testing.expect(c.sqlite3_column_int64(stmt.?, 0) >= 1);
    try std.testing.expect(c.sqlite3_column_int64(stmt.?, 1) >= 1);
}
