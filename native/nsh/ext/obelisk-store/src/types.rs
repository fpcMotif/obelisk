// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Shared data contracts crossing between the Rust `obelisk-store` nshm crate
//! and the NSH TSX user interface. Every struct derives `JsObject` so values
//! cross QuickJS directly without intermediate JSON serialization.

use nsh_core::prelude::*;

/// Resolved Obelisk storage directories and files matching `packages/core/src/paths.ts`.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct ResolvedPaths {
    /// Active storage layout: `"custom"` (`OBELISK_HOME`), `"legacy"` (`~/.obelisk`), or `"xdg"` (`OBELISK_USE_XDG=1`).
    pub layout: String,
    /// Directory holding `settings.json`.
    pub config_dir: String,
    /// Directory holding `obelisk.sqlite`, `writer.lock.sqlite`, and `.metadata_never_index`.
    pub data_dir: String,
    /// Absolute path to `settings.json`.
    pub settings_path: String,
    /// Absolute path to `obelisk.sqlite`.
    pub db_path: String,
    /// Absolute path to `writer.lock.sqlite`.
    pub writer_lock_path: String,
    /// Absolute path to the `recap` directory.
    pub recap_dir: String,
    /// Default `~/.obelisk` directory path.
    pub legacy_dir: String,
    /// Historical `~/.claude/obelisk.sqlite` database path.
    pub legacy_db_path: String,
    /// Absolute path to the macOS Spotlight `.metadata_never_index` marker inside `data_dir`.
    pub metadata_never_index_path: String,
    /// Advisory warning when `legacy_db_path` exists while a non-legacy layout is active.
    pub legacy_warning: Option<String>,
}

/// Active SQLite connection pragma values read back from the read-only WAL handle.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SqlitePragmaReport {
    /// Journal mode reported by SQLite (`"wal"` on WAL-initialized databases).
    pub journal_mode: String,
    /// Whether `PRAGMA query_only` is active on this connection.
    pub query_only: bool,
    /// Configured `PRAGMA busy_timeout` in milliseconds (`250`).
    pub busy_timeout_ms: i64,
    /// Configured `PRAGMA cache_size` (`-16000`, ~16 MiB ceiling).
    pub cache_size_kib: i64,
    /// Configured `PRAGMA temp_store` (`2` = `MEMORY`).
    pub temp_store: i64,
    /// Configured `PRAGMA mmap_size` in bytes.
    pub mmap_size_bytes: i64,
    /// Database `PRAGMA page_size` in bytes.
    pub page_size_bytes: i64,
    /// Monotonic cross-connection `PRAGMA data_version` counter.
    pub data_version: i64,
}

/// Aggregate counts across the local Obelisk SQLite index.
#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct StoreStats {
    /// Total indexed sessions.
    pub sessions: u32,
    /// Sessions with a non-empty title.
    pub titled_sessions: u32,
    /// Untitled ("quiet") sessions.
    pub quiet_sessions: u32,
    /// Total indexed messages.
    pub messages: u32,
    /// Active durable memories (`deleted_at IS NULL`).
    pub memories_active: u32,
    /// Archived/revoked durable memories (`deleted_at IS NOT NULL`).
    pub memories_archived: u32,
}

/// Summary of an indexed coding-agent provider source present in `sessions`.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SourceSummary {
    /// Canonical lowercase provider identifier (`"claude"`, `"codex"`, `"pi"`, ...).
    pub id: String,
    /// Human-readable display label.
    pub label: String,
    /// Number of sessions recorded for this provider.
    pub session_count: u32,
}

/// Summary of an indexed project present in `sessions`.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct ProjectSummary {
    /// Canonical project slug or identifier.
    pub project: String,
    /// Optional filesystem path of the project workspace.
    pub project_path: Option<String>,
    /// Number of sessions in this project under the active source filter.
    pub session_count: u32,
    /// Most recent `COALESCE(ended_at, started_at)` ISO-8601 timestamp.
    pub last_active: Option<String>,
}

/// Filter and pagination options for querying the Sessions catalogue.
#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct CatalogueQuery {
    /// Optional full-text (`messages_fts`) and metadata search query.
    pub query: Option<String>,
    /// Provider source filter (`"all"` or a provider id).
    pub source: Option<String>,
    /// Project filter (`"all"` or a project slug).
    pub project: Option<String>,
    /// Include untitled ("quiet") sessions when `true` (default `false`).
    pub include_quiet: Option<bool>,
    /// Sort newest-first when `true` (default `true`).
    pub descending: Option<bool>,
    /// Maximum rows to return (default `100`, clamped `1..=200`).
    pub limit: Option<u32>,
    /// Zero-based pagination offset.
    pub offset: Option<u32>,
}

/// One row in the Sessions catalogue, optionally carrying an FTS5 evidence snippet.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SessionCatalogueItem {
    /// Canonical composite session identifier.
    pub id: String,
    /// Display title (`"(untitled)"` when the session has no title).
    pub title: String,
    /// True when the stored title was null or empty.
    pub is_quiet: bool,
    /// Project slug or name.
    pub project: Option<String>,
    /// Filesystem workspace path of the project.
    pub project_path: Option<String>,
    /// Session start ISO-8601 timestamp.
    pub started_at: Option<String>,
    /// Session end ISO-8601 timestamp.
    pub ended_at: Option<String>,
    /// Active git branch recorded for the session.
    pub git_branch: Option<String>,
    /// Harness version recorded for the session.
    pub version: Option<String>,
    /// Stored message count for the session.
    pub message_count: u32,
    /// Source transcript path (`jsonl_path`).
    pub jsonl_path: Option<String>,
    /// Provider source identifier.
    pub source: String,
    /// Optional `started_by` provenance (`"agent"` for child sessions).
    pub started_by: Option<String>,
    /// Highlighted plain-text excerpt from `messages_fts` when `query` matched message content.
    pub match_snippet: Option<String>,
    /// UUID of the top-ranked matching visible message when `messages_fts` matched.
    pub match_message_uuid: Option<String>,
    /// Count of matching visible messages in this session for active FTS searches.
    pub match_count: u32,
}

/// Paginated response for the Sessions catalogue.
#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct SessionCataloguePage {
    /// Catalogue items for the requested page.
    pub rows: Vec<SessionCatalogueItem>,
    /// Total matching rows across all pages.
    pub total: u32,
    /// Count of untitled ("quiet") sessions matching the active source/project/query filters.
    pub quiet_total: u32,
    /// Whether `messages_fts` full-text search was executed for this query.
    pub used_fts: bool,
}

/// Single-call startup payload delivering paths, stats, filters, and first catalogue page in one hop.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct BootstrapSnapshot {
    /// Resolved Obelisk storage paths.
    pub paths: ResolvedPaths,
    /// Whether `obelisk.sqlite` currently exists on disk.
    pub db_exists: bool,
    /// Whether `.metadata_never_index` exists in `data_dir`.
    pub metadata_never_index: bool,
    /// Active read-only WAL connection pragmas when `db_exists` is true.
    pub pragmas: Option<SqlitePragmaReport>,
    /// Aggregate index counts.
    pub stats: StoreStats,
    /// Available provider sources for the source filter.
    pub sources: Vec<SourceSummary>,
    /// Available projects for the project filter.
    pub projects: Vec<ProjectSummary>,
    /// First page of the Sessions catalogue for immediate first-frame rendering.
    pub initial_catalogue: SessionCataloguePage,
}

/// Structured diff extracted in Rust from `Edit` (`old_string`/`new_string`) or unified patch tool inputs.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct ToolDiffPayload {
    /// Target file path when present in the tool input.
    pub file_path: Option<String>,
    /// Previous text for `DiffView`'s `oldValue` mode.
    pub old_value: Option<String>,
    /// Updated text for `DiffView`'s `newValue` mode.
    pub new_value: Option<String>,
    /// Unified diff patch string for `DiffView`'s `patch` mode.
    pub patch: Option<String>,
    /// Language hint inferred from `file_path` extension.
    pub language: Option<String>,
    /// Number of added lines.
    pub added_lines: u32,
    /// Number of deleted lines.
    pub deleted_lines: u32,
}

/// Subagent attachment linked to a parent tool call via `parent_tool_use_id`.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SubagentBadge {
    /// Unique subagent identifier (`subagents.agent_id`).
    pub agent_id: String,
    /// Optional subagent role or type (`subagents.agent_type`).
    pub agent_type: Option<String>,
    /// Optional task description (`subagents.description`).
    pub description: Option<String>,
    /// Total duration in milliseconds when recorded.
    pub duration_ms: Option<i64>,
    /// Total tokens consumed when recorded.
    pub total_tokens: Option<i64>,
}

/// One agent entry inside an assembled workflow run.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct WorkflowAgentView {
    /// Agent identifier (`workflow_agents.agent_id`).
    pub agent_id: String,
    /// Execution phase label.
    pub phase: Option<String>,
    /// Human-readable agent label.
    pub label: Option<String>,
    /// Execution state (`"complete"`, `"running"`, `"failed"`, ...).
    pub state: Option<String>,
    /// Model identifier when recorded.
    pub model: Option<String>,
    /// Token usage when recorded.
    pub tokens: Option<i64>,
    /// Duration in milliseconds when recorded.
    pub duration_ms: Option<i64>,
    /// Number of tool calls executed by this workflow agent.
    pub tool_calls: Option<i64>,
}

/// Assembled workflow execution metadata and phase agents.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct WorkflowView {
    /// Unique workflow run identifier (`workflows.run_id`).
    pub run_id: String,
    /// Parent tool call ID when attached to a tool invocation.
    pub parent_tool_use_id: Option<String>,
    /// Workflow name.
    pub workflow_name: Option<String>,
    /// Workflow completion status.
    pub status: Option<String>,
    /// Total duration in milliseconds.
    pub duration_ms: Option<i64>,
    /// Total tokens across the workflow run.
    pub total_tokens: Option<i64>,
    /// Number of workflow agents.
    pub agent_count: u32,
    /// Participating workflow agents.
    pub agents: Vec<WorkflowAgentView>,
}

/// Assembled tool call with bounded preview, diff payload, result, subagent, and workflow links.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct ToolCallView {
    /// Canonical tool call ID (`tool_calls.id`).
    pub id: String,
    /// Tool display name (`tool_calls.name` — display data only per ADR 0007).
    pub name: String,
    /// Canonical presentation class (`"default"` or `"skill"`).
    pub presentation: String,
    /// Single-line compact preview of the primary argument (`file_path`, `command`, `query`, ...).
    pub arg_preview: String,
    /// Bounded formatted JSON/text preview of `input_json`.
    pub input_preview: String,
    /// True when `input_json` exceeded the inline preview bound and full text is available on demand.
    pub input_truncated: bool,
    /// Extracted file path when present.
    pub file_path: Option<String>,
    /// Extracted shell or CodeAct command when present.
    pub command: Option<String>,
    /// Bounded preview of the attached `tool_results.content`.
    pub result_preview: Option<String>,
    /// True when `tool_results.content` exceeded the inline preview bound.
    pub result_truncated: bool,
    /// True when a matching visible `tool_results` record was attached.
    pub has_result: bool,
    /// True when `tool_results.is_error` is non-zero.
    pub is_error: bool,
    /// Pre-extracted diff payload when the tool input represents an edit or unified patch.
    pub diff: Option<ToolDiffPayload>,
    /// Attached subagent metadata when `subagents.parent_tool_use_id == id`.
    pub subagent: Option<SubagentBadge>,
    /// Attached workflow metadata when `workflows.parent_tool_use_id == id`.
    pub workflow: Option<WorkflowView>,
}

/// Visible session summary card (`summaries` table with `COALESCE(visibility, 'visible') = 'visible'`).
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SessionSummaryView {
    /// Summary identifier.
    pub id: String,
    /// Optional ISO-8601 timestamp.
    pub timestamp: Option<String>,
    /// Summary source tag.
    pub source: Option<String>,
    /// Markdown summary content.
    pub content: String,
    /// Input tokens consumed by a separate summary model call.
    pub input_tokens: Option<i64>,
    /// Output tokens consumed by a separate summary model call.
    pub output_tokens: Option<i64>,
}

/// One assembled timeline item produced by the ADR-0007 canonical session-detail seam.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct TimelineMessageView {
    /// Canonical message UUID.
    pub uuid: String,
    /// Normalized message type (`type` or `role`, e.g. `"user"`, `"assistant"`).
    pub message_type: String,
    /// ISO-8601 timestamp.
    pub timestamp: Option<String>,
    /// Bounded visible message text (`None` for tool-only or image-only turns).
    pub text: Option<String>,
    /// True when stored message text exceeded the initial timeline transfer bound.
    pub text_truncated: bool,
    /// Canonical `content_type` (`"text"`, `"thinking"`, `"tool_use"`, `"unknown"`, ...).
    pub content_type: Option<String>,
    /// Canonical `is_meta` flag (`true` when `is_meta != 0`).
    pub is_meta: bool,
    /// Model name when recorded on the message.
    pub model: Option<String>,
    /// Working directory (`cwd`) scoped to this message.
    pub cwd: Option<String>,
    /// Skill name when recorded on the message.
    pub skill: Option<String>,
    /// Input tokens recorded on this message.
    pub input_tokens: Option<i64>,
    /// Output tokens recorded on this message.
    pub output_tokens: Option<i64>,
    /// Turn duration in milliseconds when recorded.
    pub turn_duration_ms: Option<i64>,
    /// Attached reasoning/thinking markdown grouped onto this response (`_thinking`).
    pub thinking: Option<String>,
    /// Attached skill instructions markdown (`_skillMd`) for standalone `presentation == "skill"` calls.
    pub skill_md: Option<String>,
    /// Ordered tool calls merged onto this timeline turn.
    pub tool_calls: Vec<ToolCallView>,
}

/// Session header metadata displayed above the detail timeline.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SessionHeaderView {
    /// Canonical session identifier.
    pub id: String,
    /// Display title.
    pub title: String,
    /// Project slug.
    pub project: Option<String>,
    /// Project workspace filesystem path.
    pub project_path: Option<String>,
    /// Session start ISO-8601 timestamp.
    pub started_at: Option<String>,
    /// Session end ISO-8601 timestamp.
    pub ended_at: Option<String>,
    /// Git branch name.
    pub git_branch: Option<String>,
    /// Provider harness version.
    pub version: Option<String>,
    /// Total stored message count.
    pub message_count: u32,
    /// Source transcript path.
    pub jsonl_path: Option<String>,
    /// Provider source identifier.
    pub source: String,
    /// Optional `started_by` provenance (`"agent"`).
    pub started_by: Option<String>,
}

/// Complete ADR-0007 session detail snapshot returned to TSX in one call.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SessionDetailView {
    /// Session metadata header (`None` when the session ID was not found).
    pub session: Option<SessionHeaderView>,
    /// Provider-independent assembled timeline messages.
    pub messages: Vec<TimelineMessageView>,
    /// All workflows belonging to the session.
    pub workflows: Vec<WorkflowView>,
    /// Visible session summaries.
    pub summaries: Vec<SessionSummaryView>,
    /// All subagents recorded in this session (including any not linked to a single tool call).
    pub subagents: Vec<SubagentBadge>,
}

/// Assembled timeline for a specific subagent (`messages.agent_id == agent_id`).
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SubagentDetailView {
    /// Parent session identifier.
    pub session_id: String,
    /// Subagent identifier.
    pub agent_id: String,
    /// Optional subagent type/role.
    pub agent_type: Option<String>,
    /// Optional subagent task description.
    pub description: Option<String>,
    /// Recorded duration in milliseconds.
    pub duration_ms: Option<i64>,
    /// Recorded total token count.
    pub total_tokens: Option<i64>,
    /// Assembled visible messages and tool calls of this subagent.
    pub messages: Vec<TimelineMessageView>,
}

/// Full untruncated input and output payload for a single tool call fetched on demand.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct FullToolCallPayload {
    /// Tool call identifier.
    pub id: String,
    /// Full formatted `input_json`.
    pub input_json: String,
    /// Full `tool_results.content` when a result exists.
    pub result_content: Option<String>,
    /// Whether `tool_results.is_error` was set.
    pub is_error: bool,
}

/// Filter options for querying sync-ready approved durable memories.
#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct MemoriesQuery {
    /// Optional full-text (`memories_fts`) or substring filter.
    pub query: Option<String>,
    /// Project filter (`"all"` or a project slug).
    pub project: Option<String>,
    /// Include tombstoned (`deleted_at IS NOT NULL`) memories alongside active ones.
    pub include_deleted: Option<bool>,
    /// Return only tombstoned (`deleted_at IS NOT NULL`) memories (Archived tab).
    pub only_deleted: Option<bool>,
    /// Maximum records to return (default `200`).
    pub limit: Option<u32>,
}

/// Sync-ready durable memory record exposing Stage 1 + Stage 3 contract fields (`id`, `body`, `updated_at`, `deleted_at`).
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct MemoryRecordView {
    /// Stable memory identifier (`memories.id`).
    pub id: String,
    /// Inline markdown body (from `memories.body` column when present, else read from `memories.path`, else `summary`).
    pub body: String,
    /// Monotonic ISO-8601 last-modified timestamp (from `memories.updated_at` when present, else derived monotonically).
    pub updated_at: String,
    /// Tombstone ISO-8601 timestamp when archived/revoked (`None` while active).
    pub deleted_at: Option<String>,
    /// Optional tombstone reason (`memories.deleted_reason`).
    pub deleted_reason: Option<String>,
    /// Deterministic SHA-256 sync version digest over `(id, body, updated_at, deleted_at)`.
    pub content_hash: String,
    /// Provenance of `body`: `"inline"`, `"file"`, or `"summary-fallback"`.
    pub body_source: String,
    /// Short human summary stored in `memories.summary`.
    pub summary: String,
    /// Associated project slug.
    pub project: Option<String>,
    /// Originating session ID for one-click evidence navigation.
    pub session_id: Option<String>,
    /// Title of the originating session when present in `sessions`.
    pub session_title: Option<String>,
    /// Starting message UUID anchor in the originating session.
    pub message_start: Option<String>,
    /// Ending message UUID anchor in the originating session.
    pub message_end: Option<String>,
    /// Optional local markdown file path (`memories.path`).
    pub path: Option<String>,
    /// Optional serialized anchors metadata (`memories.anchors`).
    pub anchors: Option<String>,
    /// Creation ISO-8601 timestamp (`memories.created_at`).
    pub created_at: Option<String>,
}

/// Complete Settings and storage diagnostics snapshot.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct SettingsSnapshot {
    /// Resolved storage paths and active layout (`custom`, `legacy`, `xdg`).
    pub paths: ResolvedPaths,
    /// Whether `obelisk.sqlite` currently exists.
    pub db_exists: bool,
    /// Size of `obelisk.sqlite` in bytes (`0` when absent).
    pub db_size_bytes: i64,
    /// Size of `obelisk.sqlite-wal` in bytes (`0` when absent).
    pub wal_size_bytes: i64,
    /// Whether `<data_dir>/.metadata_never_index` is present to prevent Spotlight WAL contention.
    pub metadata_never_index: bool,
    /// Active read-only WAL connection pragmas when `db_exists` is true.
    pub pragmas: Option<SqlitePragmaReport>,
    /// Aggregate session, message, and memory counts.
    pub stats: StoreStats,
    /// Latest `__app_heartbeat__` marker from `index_state` when present.
    pub daemon_heartbeat_at: Option<String>,
    /// Latest `__app_last_successful_build__` marker from `index_state` when present.
    pub last_build_at: Option<String>,
    /// Resolved command that `triggerBuild` will invoke for `obelisk --build`.
    pub cli_resolved: Option<String>,
}

/// Outcome of invoking `obelisk --build` from Settings.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct BuildRunResult {
    /// True when the CLI exited with status 0 and reported `"ok": true` (or succeeded).
    pub ok: bool,
    /// Process exit status code (`-1` if spawning failed).
    pub exit_code: i32,
    /// Wall-clock execution time in milliseconds.
    pub duration_ms: i64,
    /// Exact command line executed.
    pub command: String,
    /// Number of sessions reported by the CLI JSON envelope when available.
    pub sessions_indexed: Option<i64>,
    /// Number of messages reported by the CLI JSON envelope when available.
    pub messages_indexed: Option<i64>,
    /// True when daemon arbitration reported `"skipped": true` (`daemon_active`).
    pub skipped: bool,
    /// Optional skip or failure reason from the CLI envelope or stderr.
    pub reason: Option<String>,
    /// Captured stdout text.
    pub stdout: String,
    /// Captured stderr text.
    pub stderr: String,
}

/// Live filesystem/WAL change notification emitted by the `notify` watcher.
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct WatchEvent {
    /// Monotonic watcher revision counter for this store instance.
    pub revision: u32,
    /// Path that triggered the coalesced refresh.
    pub changed_path: String,
    /// Whether `obelisk.sqlite` exists after the event.
    pub db_exists: bool,
    /// Current SQLite `PRAGMA data_version` (`0` if the DB is absent).
    pub data_version: i64,
}
