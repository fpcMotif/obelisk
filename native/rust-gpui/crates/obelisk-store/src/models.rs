// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::path::PathBuf;
use serde::{Deserialize, Serialize};

use crate::paths::ObeliskPaths;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum SourceFilter {
    #[default]
    All,
    DefaultClaude,
    Specific(String),
}

impl SourceFilter {
    pub fn from_opt_str(value: Option<&str>) -> Self {
        match value {
            Some("all") => Self::All,
            Some(s) if !s.trim().is_empty() => Self::Specific(s.to_string()),
            _ => Self::DefaultClaude,
        }
    }

    pub fn label(&self) -> &str {
        match self {
            Self::All => "all",
            Self::DefaultClaude => "claude",
            Self::Specific(s) => s.as_str(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CatalogueQuery {
    pub source: SourceFilter,
    pub project: Option<String>,
    pub query: Option<String>,
    pub quiet: bool,
    pub descending: bool,
    pub offset: usize,
    pub limit: usize,
}

impl Default for CatalogueQuery {
    fn default() -> Self {
        Self {
            source: SourceFilter::All,
            project: None,
            query: None,
            quiet: false,
            descending: true,
            offset: 0,
            limit: 100,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionSummary {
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
}

impl SessionSummary {
    pub fn effective_timestamp(&self) -> Option<&str> {
        self.ended_at.as_deref().or(self.started_at.as_deref())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct CataloguePage {
    pub rows: Vec<SessionSummary>,
    pub total: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FtsSearchQuery {
    pub query: String,
    pub source: SourceFilter,
    pub project: Option<String>,
    pub session_id: Option<String>,
    pub include_meta: bool,
    pub fallback_or: bool,
    pub snippet_tokens: u32,
    pub limit: usize,
}

impl Default for FtsSearchQuery {
    fn default() -> Self {
        Self {
            query: String::new(),
            source: SourceFilter::All,
            project: None,
            session_id: None,
            include_meta: false,
            fallback_or: true,
            snippet_tokens: 24,
            limit: 50,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FtsMessageHit {
    pub uuid: String,
    pub session_id: String,
    pub snippet: String,
    pub text_length: usize,
    pub role: Option<String>,
    pub content_type: Option<String>,
    pub is_meta: bool,
    pub timestamp: Option<String>,
    pub model: Option<String>,
    pub cwd: Option<String>,
    pub source: String,
    pub session_title: Option<String>,
    pub session_project: Option<String>,
    pub session_started_at: Option<String>,
    pub rank: f64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectFacet {
    pub project: String,
    pub project_path: Option<String>,
    pub session_count: usize,
    pub last_active: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceStat {
    pub source: String,
    pub session_count: usize,
    pub last_indexed: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MessageVisibility {
    Visible,
    Inactive,
    Hidden,
}

impl MessageVisibility {
    pub fn from_db_opt(value: Option<&str>) -> Self {
        match value {
            None | Some("visible") => Self::Visible,
            Some("inactive") => Self::Inactive,
            Some(_) => Self::Hidden,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum ToolPresentationKind {
    #[default]
    Default,
    Skill,
}

impl ToolPresentationKind {
    pub fn from_db_opt(value: Option<&str>) -> Self {
        match value {
            Some("skill") => Self::Skill,
            _ => Self::Default,
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct RawMessageRow {
    pub uuid: String,
    pub session_id: Option<String>,
    pub msg_type: Option<String>,
    pub role: Option<String>,
    pub parent_uuid: Option<String>,
    pub timestamp: Option<String>,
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
}

#[derive(Debug, Clone, Default)]
pub struct RawToolCallRow {
    pub id: String,
    pub message_uuid: String,
    pub session_id: Option<String>,
    pub name: String,
    pub presentation: Option<String>,
    pub input_json: Option<String>,
    pub file_path: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct RawToolResultRow {
    pub tool_use_id: String,
    pub message_uuid: Option<String>,
    pub session_id: Option<String>,
    pub content: Option<String>,
    pub file_path: Option<String>,
    pub is_error: bool,
}

#[derive(Debug, Clone, Default)]
pub struct RawSubagentRow {
    pub agent_id: String,
    pub session_id: Option<String>,
    pub parent_tool_use_id: Option<String>,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
}

#[derive(Debug, Clone, Default)]
pub struct RawWorkflowAgentRow {
    pub agent_id: String,
    pub run_id: Option<String>,
    pub session_id: Option<String>,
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

#[derive(Debug, Clone, Default)]
pub struct RawWorkflowRow {
    pub run_id: String,
    pub session_id: Option<String>,
    pub parent_tool_use_id: Option<String>,
    pub task_id: Option<String>,
    pub script: Option<String>,
    pub result_json: Option<String>,
    pub timestamp: Option<String>,
    pub agent_count: Option<usize>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub status: Option<String>,
    pub workflow_name: Option<String>,
    pub agents: Vec<RawWorkflowAgentRow>,
}

#[derive(Debug, Clone, Default)]
pub struct RawSummaryRow {
    pub id: String,
    pub session_id: Option<String>,
    pub timestamp: Option<String>,
    pub source: Option<String>,
    pub content: Option<String>,
    pub visibility: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
}

#[derive(Debug, Clone, Default)]
pub struct SessionDetailRows {
    pub session: Option<SessionSummary>,
    pub messages: Vec<RawMessageRow>,
    pub tool_calls: Vec<RawToolCallRow>,
    pub tool_results: Vec<RawToolResultRow>,
    pub subagents: Vec<RawSubagentRow>,
    pub workflows: Vec<RawWorkflowRow>,
    pub summaries: Vec<RawSummaryRow>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ToolResultDetail {
    pub tool_use_id: String,
    pub message_uuid: String,
    pub session_id: String,
    pub content: String,
    pub file_path: Option<String>,
    pub is_error: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SubagentRef {
    pub agent_id: String,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkflowAgentDetail {
    pub agent_id: String,
    pub phase: Option<String>,
    pub label: Option<String>,
    pub state: Option<String>,
    pub tokens: Option<i64>,
    pub duration_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WorkflowDetail {
    pub run_id: String,
    pub parent_tool_use_id: Option<String>,
    pub workflow_name: Option<String>,
    pub status: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub agent_count: usize,
    pub agents: Vec<WorkflowAgentDetail>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SummaryDetail {
    pub id: String,
    pub session_id: String,
    pub timestamp: Option<String>,
    pub source: String,
    pub content: String,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DiffLineKind {
    Context,
    Add,
    Del,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiffLine {
    pub kind: DiffLineKind,
    pub old_no: Option<usize>,
    pub new_no: Option<usize>,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiffBlock {
    pub file_path: Option<String>,
    pub additions: usize,
    pub deletions: usize,
    pub lines: Vec<DiffLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum FormattedToolBody {
    Diff {
        diff: DiffBlock,
        output_chip: Option<String>,
        is_error: bool,
    },
    Terminal {
        command: String,
        description: Option<String>,
        output: String,
        is_error: bool,
    },
    CodeAct {
        source: String,
        status: String,
        cell_id: Option<String>,
        blocks: Vec<String>,
        truncated: bool,
    },
    FileContent {
        label: String,
        path: Option<String>,
        lines: Vec<(String, String)>,
        output_chip: Option<String>,
        is_error: bool,
    },
    Structured {
        arg_fields: Vec<(String, String)>,
        pretty_input: String,
        pretty_output: Option<String>,
        is_error: bool,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledToolCall {
    pub id: String,
    pub name: String,
    pub presentation: ToolPresentationKind,
    pub input_json: Option<String>,
    pub arg_preview: String,
    pub result: Option<ToolResultDetail>,
    pub subagent: Option<SubagentRef>,
    pub workflow: Option<WorkflowDetail>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssembledMessage {
    pub uuid: String,
    pub msg_type: Option<String>,
    pub parent_uuid: Option<String>,
    pub timestamp: Option<String>,
    pub text: Option<String>,
    pub content_type: Option<String>,
    pub is_meta: bool,
    pub session_id: Option<String>,
    pub cwd: Option<String>,
    pub model: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub turn_duration_ms: Option<i64>,
    pub tool_calls: Vec<AssembledToolCall>,
    pub thinking: Option<String>,
    pub skill_md: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum TimelineItemKind {
    Message,
    Thinking,
    Meta,
    Skill,
    Workflow { call_index: usize },
    WorkflowTools { excluded_call_index: usize },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimelineItem {
    pub key: String,
    pub anchor_uuid: String,
    pub message_uuid: String,
    pub kind: TimelineItemKind,
    pub message: AssembledMessage,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct SessionDetailSnapshot {
    pub session: Option<SessionSummary>,
    pub messages: Vec<AssembledMessage>,
    pub items: Vec<TimelineItem>,
    pub workflows: Vec<WorkflowDetail>,
    pub summaries: Vec<SummaryDetail>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemoryBodySource {
    InlineColumn,
    LocalFile,
    SummaryFallback,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoryRecord {
    pub id: String,
    pub body: String,
    pub body_source: MemoryBodySource,
    pub updated_at: String,
    pub deleted_at: Option<String>,
    pub deleted_reason: Option<String>,
    pub content_hash: String,
    pub session_id: Option<String>,
    pub session_title: Option<String>,
    pub project: Option<String>,
    pub message_start: Option<String>,
    pub message_end: Option<String>,
    pub path: Option<String>,
    pub anchors: Option<String>,
    pub summary: Option<String>,
    pub created_at: Option<String>,
}

impl MemoryRecord {
    pub fn is_archived(&self) -> bool {
        self.deleted_at.is_some()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PragmaDiagnostics {
    pub read_only: bool,
    pub journal_mode: String,
    pub busy_timeout_ms: i64,
    pub cache_size: i64,
    pub temp_store: i64,
    pub mmap_size: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct StoreStats {
    pub total_sessions: usize,
    pub titled_sessions: usize,
    pub quiet_sessions: usize,
    pub active_memories: usize,
    pub archived_memories: usize,
    pub sources: Vec<SourceStat>,
    pub db_bytes: u64,
    pub wal_bytes: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SettingsSnapshot {
    pub paths: ObeliskPaths,
    pub db_exists: bool,
    pub metadata_never_index_path: PathBuf,
    pub metadata_never_index_present: bool,
    pub pragmas: Option<PragmaDiagnostics>,
    pub stats: StoreStats,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BuildTriggerResult {
    pub command: String,
    pub exit_code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
    pub duration_ms: u128,
    pub succeeded: bool,
}
