// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! UI-free domain types shared between the SQLite store/projection module
//! (`store.zig`), the NanoUI presentation layer, and headless test suites.

const std = @import("std");

pub const StorageLayout = enum {
    custom,
    legacy,
    xdg,

    pub fn label(self: StorageLayout) []const u8 {
        return switch (self) {
            .custom => "custom",
            .legacy => "legacy",
            .xdg => "xdg",
        };
    }
};

pub const ObeliskPaths = struct {
    layout: StorageLayout,
    config_dir: []const u8,
    data_dir: []const u8,
    settings_path: []const u8,
    db_path: []const u8,
    writer_lock_path: []const u8,
    recap_dir: []const u8,
    legacy_dir: []const u8,
    legacy_db_path: []const u8,
    metadata_never_index_path: []const u8,

    pub fn deinit(self: *const ObeliskPaths, gpa: std.mem.Allocator) void {
        gpa.free(self.config_dir);
        gpa.free(self.data_dir);
        gpa.free(self.settings_path);
        gpa.free(self.db_path);
        gpa.free(self.writer_lock_path);
        gpa.free(self.recap_dir);
        gpa.free(self.legacy_dir);
        gpa.free(self.legacy_db_path);
        gpa.free(self.metadata_never_index_path);
    }
};

pub const OpenOptions = struct {
    busy_timeout_ms: u32 = 250,
    cache_size_kib: i32 = -16000,
    mmap_size_bytes: u64 = 64 * 1024 * 1024,
};

pub const SourceSummary = struct {
    source: []const u8,
    session_count: u32,
    last_indexed: ?[]const u8 = null,
};

pub const ProjectSummary = struct {
    project: []const u8,
    project_path: ?[]const u8 = null,
    session_count: u32,
    last_active: ?[]const u8 = null,
};

pub const CatalogueFilter = struct {
    query: []const u8 = "",
    project: ?[]const u8 = null,
    source: ?[]const u8 = null,
    include_quiet: bool = false,
    quiet_only: bool = false,
    metadata_only: bool = false,
    descending: bool = true,
    limit: u32 = 100,
    offset: u32 = 0,
};

pub const SessionSummary = struct {
    id: []const u8,
    title: ?[]const u8 = null,
    project: ?[]const u8 = null,
    project_path: ?[]const u8 = null,
    started_at: ?[]const u8 = null,
    ended_at: ?[]const u8 = null,
    git_branch: ?[]const u8 = null,
    version: ?[]const u8 = null,
    message_count: i64 = 0,
    jsonl_path: ?[]const u8 = null,
    source: []const u8 = "claude",
    started_by: ?[]const u8 = null,
    fts_snippet: ?[]const u8 = null,
    fts_hit_uuid: ?[]const u8 = null,
    fts_match_count: u32 = 0,
};

pub const CataloguePage = struct {
    rows: []const SessionSummary,
    total: u32,
    used_fts: bool = false,
};

pub const FtsSearchFilter = struct {
    query: []const u8,
    project: ?[]const u8 = null,
    source: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    include_meta: bool = false,
    fallback_or: bool = true,
    snippet_tokens: u32 = 20,
    limit: u32 = 50,
};

pub const FtsHit = struct {
    uuid: []const u8,
    session_id: []const u8,
    snippet: []const u8,
    role: ?[]const u8 = null,
    timestamp: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    is_meta: bool = false,
    source: []const u8 = "claude",
    session_title: ?[]const u8 = null,
    project: ?[]const u8 = null,
    rank: f64 = 0,
};

pub const ToolPresentation = enum {
    default,
    skill,

    pub fn fromString(raw: ?[]const u8) ToolPresentation {
        if (raw) |s| {
            if (std.mem.eql(u8, s, "skill")) return .skill;
        }
        return .default;
    }
};

pub const DiffLineKind = enum {
    context,
    del,
    add,
};

pub const DiffLine = struct {
    kind: DiffLineKind,
    text: []const u8,
    old_line: ?u32 = null,
    new_line: ?u32 = null,
};

pub const ToolDiff = struct {
    file_path: ?[]const u8 = null,
    adds: u32 = 0,
    dels: u32 = 0,
    lines: []const DiffLine = &.{},
};

pub const ToolResult = struct {
    tool_use_id: []const u8,
    message_uuid: []const u8,
    session_id: []const u8,
    content: []const u8,
    file_path: ?[]const u8 = null,
    is_error: bool = false,
};

pub const SubagentInfo = struct {
    agent_id: []const u8,
    session_id: []const u8,
    parent_tool_use_id: ?[]const u8 = null,
    agent_type: ?[]const u8 = null,
    description: ?[]const u8 = null,
    duration_ms: ?i64 = null,
    total_tokens: ?i64 = null,
};

pub const WorkflowAgent = struct {
    agent_id: []const u8,
    phase: ?[]const u8 = null,
    label: ?[]const u8 = null,
    model: ?[]const u8 = null,
    state: ?[]const u8 = null,
    tokens: ?i64 = null,
    duration_ms: ?i64 = null,
    tool_calls: ?i64 = null,
};

pub const WorkflowInfo = struct {
    run_id: []const u8,
    parent_tool_use_id: ?[]const u8 = null,
    workflow_name: ?[]const u8 = null,
    status: ?[]const u8 = null,
    duration_ms: ?i64 = null,
    total_tokens: ?i64 = null,
    agent_count: u32 = 0,
    script: ?[]const u8 = null,
    result_json: ?[]const u8 = null,
    agents: []const WorkflowAgent = &.{},
};

pub const AssembledToolCall = struct {
    id: []const u8,
    name: []const u8,
    presentation: ToolPresentation = .default,
    input_json: []const u8 = "",
    file_path: ?[]const u8 = null,
    arg_preview: []const u8 = "",
    command: ?[]const u8 = null,
    diff: ?ToolDiff = null,
    result: ?ToolResult = null,
    subagent: ?SubagentInfo = null,
    workflow: ?WorkflowInfo = null,
};

pub const AssembledMessage = struct {
    uuid: []const u8,
    session_id: ?[]const u8 = null,
    type: ?[]const u8 = null,
    role: ?[]const u8 = null,
    parent_uuid: ?[]const u8 = null,
    timestamp: ?[]const u8 = null,
    text: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    is_meta: bool = false,
    model: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    skill: ?[]const u8 = null,
    turn_duration_ms: ?i64 = null,
    input_tokens: ?i64 = null,
    output_tokens: ?i64 = null,
    harness_kind: ?[]const u8 = null,
    thinking: ?[]const u8 = null,
    skill_md: ?[]const u8 = null,
    tool_calls: []const AssembledToolCall = &.{},
};

pub const SessionSummaryRecord = struct {
    id: []const u8,
    session_id: []const u8,
    timestamp: ?[]const u8 = null,
    source: ?[]const u8 = null,
    content: []const u8,
    input_tokens: ?i64 = null,
    output_tokens: ?i64 = null,
};

pub const SessionDetailSnapshot = struct {
    session: ?SessionSummary = null,
    messages: []const AssembledMessage = &.{},
    subagents: []const SubagentInfo = &.{},
    workflows: []const WorkflowInfo = &.{},
    summaries: []const SessionSummaryRecord = &.{},
};

pub const MemoryBodySource = enum {
    inline_column,
    local_file,
    summary_fallback,
    empty,

    pub fn label(self: MemoryBodySource) []const u8 {
        return switch (self) {
            .inline_column => "inline (sync-ready)",
            .local_file => "local markdown file",
            .summary_fallback => "summary fallback",
            .empty => "empty",
        };
    }
};

pub const MemoryFilter = struct {
    query: []const u8 = "",
    project: ?[]const u8 = null,
    include_deleted: bool = false,
    deleted_only: bool = false,
    descending: bool = true,
    limit: u32 = 100,
};

pub const MemoryProjectCount = struct {
    project: []const u8,
    active: u32 = 0,
    archived: u32 = 0,
};

/// Sync-ready memory record contract (Track 3 / Stage 1):
/// always exposes stable `id`, markdown `body`, monotonic `updated_at`, and
/// `deleted_at` tombstone alongside existing local provenance fields.
pub const MemoryRecord = struct {
    id: []const u8,
    body: []const u8,
    updated_at: []const u8,
    deleted_at: ?[]const u8 = null,
    deleted_reason: ?[]const u8 = null,
    summary: []const u8 = "",
    path: ?[]const u8 = null,
    project: ?[]const u8 = null,
    session_id: ?[]const u8 = null,
    session_title: ?[]const u8 = null,
    message_start: ?[]const u8 = null,
    message_end: ?[]const u8 = null,
    anchors: ?[]const u8 = null,
    created_at: ?[]const u8 = null,
    content_hash: ?[]const u8 = null,
    body_source: MemoryBodySource = .empty,
};

pub const StoreDiagnostics = struct {
    db_path: []const u8,
    db_exists: bool,
    db_size_bytes: u64 = 0,
    journal_mode: []const u8 = "unknown",
    busy_timeout_ms: i64 = 0,
    cache_size_kib: i64 = 0,
    temp_store: i64 = 0,
    mmap_size_bytes: i64 = 0,
    page_size_bytes: i64 = 0,
    read_only: bool = true,
    metadata_never_index_present: bool = false,
    session_count: u32 = 0,
    active_memory_count: u32 = 0,
    archived_memory_count: u32 = 0,
    daemon_heartbeat_mtime: ?f64 = null,
    last_successful_build_mtime: ?f64 = null,
    sources: []const SourceSummary = &.{},
};
