// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ObeliskStorageLayout {
    Custom,
    Legacy,
    Xdg,
}

impl ObeliskStorageLayout {
    pub fn label(self) -> &'static str {
        match self {
            Self::Custom => "Custom (OBELISK_HOME)",
            Self::Legacy => "Legacy (~/.obelisk)",
            Self::Xdg => "XDG (OBELISK_USE_XDG=1)",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ObeliskPaths {
    pub layout: ObeliskStorageLayout,
    pub config_dir: PathBuf,
    pub data_dir: PathBuf,
    pub settings_path: PathBuf,
    pub db_path: PathBuf,
    pub writer_lock_path: PathBuf,
    pub recap_dir: PathBuf,
    pub spotlight_marker_path: PathBuf,
    pub legacy_dir: PathBuf,
    pub legacy_db_path: PathBuf,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StoreOpenConfig {
    pub busy_timeout_ms: u32,
    pub cache_size_kib: i32,
    pub mmap_size_bytes: u64,
    pub stmt_cache_capacity: usize,
}

impl Default for StoreOpenConfig {
    fn default() -> Self {
        Self {
            busy_timeout_ms: 250,
            cache_size_kib: -16_000,
            mmap_size_bytes: 268_435_456, // 256 MiB read-only OS file-backed mmap window
            stmt_cache_capacity: 24,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PragmaSnapshot {
    pub busy_timeout_ms: i64,
    pub query_only: bool,
    pub cache_size_kib: i64,
    pub temp_store: i64,
    pub mmap_size_bytes: i64,
    pub journal_mode: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WalChangeStamp {
    pub data_version: i64,
    pub db_len: u64,
    pub wal_len: u64,
    pub wal_mtime_ns: i128,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CatalogueQuery {
    pub source: Option<String>,
    pub project: Option<String>,
    pub search: Option<String>,
    pub include_quiet: bool,
    pub sort_desc: bool,
    pub limit: usize,
    pub offset: usize,
}

impl Default for CatalogueQuery {
    fn default() -> Self {
        Self {
            source: None,
            project: None,
            search: None,
            include_quiet: false,
            sort_desc: true,
            limit: 250,
            offset: 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionSummaryRow {
    pub id: String,
    pub title: Option<String>,
    pub project: Option<String>,
    pub project_path: Option<String>,
    pub started_at: Option<String>,
    pub ended_at: Option<String>,
    pub git_branch: Option<String>,
    pub version: Option<String>,
    pub message_count: i64,
    pub jsonl_path: Option<String>,
    pub source: String,
    pub started_by: Option<String>,
    pub is_quiet: bool,
}

impl SessionSummaryRow {
    pub fn display_title(&self) -> &str {
        self.title
            .as_deref()
            .filter(|t| !t.trim().is_empty())
            .unwrap_or("Untitled session")
    }

    pub fn effective_timestamp(&self) -> Option<&str> {
        self.ended_at.as_deref().or(self.started_at.as_deref())
    }

    pub fn project_label(&self) -> String {
        format_project_label(self.project.as_deref(), self.project_path.as_deref())
    }
}

pub fn format_project_label(project: Option<&str>, project_path: Option<&str>) -> String {
    let Some(proj) = project.filter(|s| !s.is_empty()) else {
        return "(no project)".to_string();
    };
    if let Some(path_str) = project_path.filter(|s| !s.is_empty()) {
        let trimmed = path_str.trim_end_matches(['/', '\\']);
        if let Some(last) = trimmed.rsplit(['/', '\\']).next().filter(|s| !s.is_empty()) {
            return last.to_string();
        }
    }
    let stripped = proj.trim_start_matches('-');
    if stripped.is_empty() {
        proj.to_string()
    } else {
        stripped.to_string()
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct FtsSearchHit {
    pub message_uuid: String,
    pub session_id: String,
    pub snippet: String,
    pub role: Option<String>,
    pub message_type: Option<String>,
    pub content_type: Option<String>,
    pub timestamp: Option<String>,
    pub model: Option<String>,
    pub cwd: Option<String>,
    pub source: String,
    pub session_title: Option<String>,
    pub session_project: Option<String>,
    pub session_project_path: Option<String>,
    pub session_branch: Option<String>,
    pub rank: f64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectFacet {
    pub project: String,
    pub project_path: Option<String>,
    pub display_label: String,
    pub session_count: usize,
    pub last_active: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SourceFacet {
    pub source: String,
    pub session_count: usize,
    pub last_active: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct CatalogueSnapshot {
    pub db_missing: bool,
    pub sessions: Vec<SessionSummaryRow>,
    pub fts_hits: Vec<FtsSearchHit>,
    pub quiet_count: usize,
    pub total_session_count: usize,
    pub projects: Vec<ProjectFacet>,
    pub sources: Vec<SourceFacet>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PayloadPolicy {
    Full,
    BoundedInline { max_inline_bytes: usize },
}

impl Default for PayloadPolicy {
    fn default() -> Self {
        Self::BoundedInline {
            max_inline_bytes: 16_384,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CanonicalVisibility {
    Visible,
    Inactive,
    Hidden,
}

impl CanonicalVisibility {
    pub fn from_db(raw: Option<&str>) -> Self {
        match raw {
            None | Some("visible") => Self::Visible,
            Some("inactive") => Self::Inactive,
            _ => Self::Hidden,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ToolPresentation {
    Default,
    Skill,
}

impl ToolPresentation {
    pub fn from_db(raw: Option<&str>) -> Self {
        match raw {
            Some("skill") => Self::Skill,
            _ => Self::Default,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawMessageRow {
    pub uuid: String,
    pub session_id: String,
    pub message_type: Option<String>,
    pub parent_uuid: Option<String>,
    pub timestamp: Option<String>,
    pub role: Option<String>,
    pub text: Option<String>,
    pub content_type: Option<String>,
    pub is_meta: bool,
    pub visibility: Option<String>,
    pub model: Option<String>,
    pub is_sidechain: bool,
    pub agent_id: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cwd: Option<String>,
    pub skill: Option<String>,
    pub turn_duration_ms: Option<i64>,
    pub source: Option<String>,
    pub harness_kind: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawToolCallRow {
    pub id: String,
    pub message_uuid: String,
    pub session_id: String,
    pub name: Option<String>,
    pub presentation: Option<String>,
    pub input_json: Option<String>,
    pub input_total_bytes: usize,
    pub is_truncated_preview: bool,
    pub file_path: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawToolResultRow {
    pub tool_use_id: String,
    pub message_uuid: String,
    pub session_id: String,
    pub content: Option<String>,
    pub content_total_bytes: usize,
    pub is_truncated_preview: bool,
    pub file_path: Option<String>,
    pub is_error: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SubagentRow {
    pub agent_id: String,
    pub session_id: String,
    pub parent_tool_use_id: Option<String>,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub message_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkflowAgentRow {
    pub agent_id: String,
    pub run_id: String,
    pub session_id: String,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub phase: Option<String>,
    pub label: Option<String>,
    pub model: Option<String>,
    pub state: Option<String>,
    pub duration_ms: Option<i64>,
    pub tokens: Option<i64>,
    pub tool_calls: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkflowRow {
    pub run_id: String,
    pub session_id: String,
    pub parent_tool_use_id: Option<String>,
    pub task_id: Option<String>,
    pub script: Option<String>,
    pub result_json: Option<String>,
    pub timestamp: Option<String>,
    pub agent_count: usize,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub status: Option<String>,
    pub workflow_name: Option<String>,
    pub agents: Vec<WorkflowAgentRow>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SummaryRow {
    pub id: String,
    pub session_id: String,
    pub timestamp: Option<String>,
    pub source: Option<String>,
    pub content: Option<String>,
    pub visibility: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
}

#[derive(Debug, Clone, Default)]
pub struct SessionDetailInput {
    pub session: Option<SessionSummaryRow>,
    pub messages: Vec<RawMessageRow>,
    pub tool_calls: Vec<RawToolCallRow>,
    pub tool_results: Vec<RawToolResultRow>,
    pub subagents: Vec<SubagentRow>,
    pub workflows: Vec<WorkflowRow>,
    pub workflow_agents: Vec<WorkflowAgentRow>,
    pub summaries: Vec<SummaryRow>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledToolResult {
    pub tool_use_id: String,
    pub message_uuid: String,
    pub content: Option<String>,
    pub content_total_bytes: usize,
    pub is_truncated_preview: bool,
    pub file_path: Option<String>,
    pub is_error: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledToolCall {
    pub id: String,
    pub message_uuid: String,
    pub name: String,
    pub presentation: ToolPresentation,
    pub input_json: Option<String>,
    pub input_total_bytes: usize,
    pub is_truncated_preview: bool,
    pub file_path: Option<String>,
    pub result: Option<AssembledToolResult>,
    pub subagent: Option<SubagentRow>,
    pub workflow: Option<WorkflowRow>,
}

impl AssembledToolCall {
    pub fn has_error(&self) -> bool {
        self.result.as_ref().is_some_and(|r| {
            r.is_error
                || r.content
                    .as_deref()
                    .is_some_and(|c| c.starts_with("Exit code ") && !c.starts_with("Exit code 0"))
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledMessage {
    pub uuid: String,
    pub session_id: String,
    pub effective_type: String,
    pub parent_uuid: Option<String>,
    pub timestamp: Option<String>,
    pub role: Option<String>,
    pub text: Option<String>,
    pub content_type: Option<String>,
    pub is_meta: bool,
    pub model: Option<String>,
    pub is_sidechain: bool,
    pub agent_id: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cwd: Option<String>,
    pub skill: Option<String>,
    pub turn_duration_ms: Option<i64>,
    pub harness_kind: Option<String>,
    pub thinking: Option<String>,
    pub skill_md: Option<String>,
    pub tool_calls: Vec<AssembledToolCall>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledSessionDetail {
    pub session: Option<SessionSummaryRow>,
    pub messages: Vec<AssembledMessage>,
    pub subagents: Vec<SubagentRow>,
    pub workflows: Vec<WorkflowRow>,
    pub summaries: Vec<SummaryRow>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum MemoryScope {
    #[default]
    Active,
    Archived,
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MemorySchemaCaps {
    pub has_memories_table: bool,
    pub has_memories_fts: bool,
    pub has_body_col: bool,
    pub has_updated_at_col: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoryAnchor {
    pub path: String,
    #[serde(default)]
    pub line: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoryRecord {
    pub id: String,
    pub session_id: Option<String>,
    pub session_title: Option<String>,
    pub project: Option<String>,
    pub message_start: Option<String>,
    pub message_end: Option<String>,
    pub path: Option<String>,
    pub anchors: Vec<MemoryAnchor>,
    pub summary: Option<String>,
    pub body: Option<String>,
    pub created_at: Option<String>,
    pub updated_at: Option<String>,
    pub deleted_at: Option<String>,
    pub deleted_reason: Option<String>,
}

impl MemoryRecord {
    pub fn effective_updated_at(&self) -> Option<&str> {
        self.updated_at.as_deref().or(self.created_at.as_deref())
    }

    pub fn is_deleted(&self) -> bool {
        self.deleted_at.as_deref().is_some_and(|s| !s.is_empty())
    }

    pub fn has_inline_body(&self) -> bool {
        self.body.as_deref().is_some_and(|s| !s.is_empty())
    }

    pub fn display_title(&self) -> &str {
        self.summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or(self.path.as_deref())
            .unwrap_or(&self.id)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ResolvedMemoryBody {
    Inline(String),
    FromFile { path: PathBuf, markdown: String },
    MissingFile { path: PathBuf, error: String },
    Empty,
}

impl ResolvedMemoryBody {
    pub fn markdown_or_placeholder(&self) -> &str {
        match self {
            Self::Inline(md) => md.as_str(),
            Self::FromFile { markdown, .. } => markdown.as_str(),
            Self::MissingFile { .. } => "File not found or empty.",
            Self::Empty => "No markdown body recorded.",
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct IndexHealthSnapshot {
    pub db_exists: bool,
    pub db_size_bytes: u64,
    pub wal_size_bytes: u64,
    pub spotlight_excluded: bool,
    pub tracked_unit_count: usize,
    pub last_build_ms: Option<f64>,
    pub app_last_successful_build_ms: Option<f64>,
    pub app_heartbeat_ms: Option<f64>,
    pub daemon_active: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BuildRunOutput {
    pub ok: bool,
    pub exit_code: Option<i32>,
    pub db_path: Option<String>,
    pub stdout: String,
    pub stderr: String,
    pub summary_message: String,
}

pub trait BuildCommandRunner: Send + Sync {
    fn run_build(&self, paths: &ObeliskPaths) -> Result<BuildRunOutput, String>;
}
