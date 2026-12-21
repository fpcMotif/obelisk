// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

export type ObeliskLayout = 'custom' | 'legacy' | 'xdg';

export interface ObeliskPaths {
  layout: ObeliskLayout;
  homeDir: string;
  configDir: string;
  dataDir: string;
  dbPath: string;
  settingsPath: string;
  writerLockPath: string;
  recapDir: string;
  spotlightMarkerPath: string;
}

export interface SessionMetadata {
  id: string;
  title: string | null;
  project: string | null;
  project_path: string | null;
  started_at: string | null;
  ended_at: string | null;
  git_branch: string | null;
  version: string | null;
  message_count: number;
  jsonl_path: string | null;
  source: string;
  started_by: string | null;
}

export interface SessionCatalogueResult {
  rows: SessionMetadata[];
  total: number;
  quietTotal: number;
}

export interface FtsMessageHit {
  uuid: string;
  session_id: string;
  snippet_text: string;
  text: string | null;
  content_type: string | null;
  is_meta: number;
  role: string | null;
  timestamp: string | null;
  model: string | null;
  cwd: string | null;
  visibility: string;
  source: string;
  session_title: string | null;
  project: string | null;
  started_at: string | null;
  rank: number;
}

export interface ProjectSummary {
  project: string;
  project_path: string | null;
  session_count: number;
  last_active: string | null;
}

export interface SourceSummary {
  source: string;
  session_count: number;
  last_session_at: string | null;
}

export interface RawMessageRow {
  uuid: string;
  session_id: string;
  type: string | null;
  parent_uuid: string | null;
  timestamp: string | null;
  role: string | null;
  text: string | null;
  content_type: string | null;
  is_meta: number;
  visibility: string | null;
  model: string | null;
  is_sidechain: number;
  agent_id: string | null;
  input_tokens: number | null;
  output_tokens: number | null;
  cwd: string | null;
  skill: string | null;
  turn_duration_ms: number | null;
  source: string | null;
  harness_kind: string | null;
}

export interface RawToolCallRow {
  id: string;
  message_uuid: string;
  session_id: string;
  name: string | null;
  presentation: string | null;
  input_json: string | null;
  file_path: string | null;
}

export interface RawToolResultRow {
  tool_use_id: string;
  message_uuid: string;
  session_id: string;
  content: string | null;
  file_path: string | null;
  is_error: number;
}

export interface RawSubagentRow {
  agent_id: string;
  session_id: string;
  parent_tool_use_id: string | null;
  agent_type: string | null;
  description: string | null;
  duration_ms: number | null;
  total_tokens: number | null;
}

export interface RawWorkflowAgentRow {
  agent_id: string;
  run_id: string;
  session_id: string;
  agent_type: string | null;
  description: string | null;
  phase: string | null;
  label: string | null;
  model: string | null;
  state: string | null;
  duration_ms: number | null;
  tokens: number | null;
  tool_calls: number | null;
}

export interface RawWorkflowRow {
  run_id: string;
  session_id: string;
  parent_tool_use_id: string | null;
  task_id: string | null;
  script: string | null;
  result_json: string | null;
  timestamp: string | null;
  agent_count: number | null;
  duration_ms: number | null;
  total_tokens: number | null;
  status: string | null;
  workflow_name: string | null;
}

export interface RawSummaryRow {
  id: string;
  session_id: string;
  timestamp: string | null;
  source: string | null;
  content: string | null;
  visibility: string | null;
  input_tokens: number | null;
  output_tokens: number | null;
}

export interface AssembledWorkflow extends RawWorkflowRow {
  agent_count: number;
  agents: RawWorkflowAgentRow[];
}

export interface AssembledToolResult {
  tool_use_id: string;
  message_uuid: string;
  session_id: string;
  content: string | null;
  file_path: string | null;
  is_error: number;
}

export interface AssembledSubagentRef {
  agent_id: string;
  agent_type: string | null;
  description: string | null;
  duration_ms: number | null;
  total_tokens: number | null;
}

export interface AssembledToolCall {
  id: string;
  name: string;
  presentation: 'default' | 'skill';
  input_json: string | null;
  file_path: string | null;
  result: AssembledToolResult | null;
  subagent: AssembledSubagentRef | null;
  workflow: AssembledWorkflow | null;
}

export interface AssembledMessage {
  uuid: string;
  session_id: string;
  type: string;
  parent_uuid: string | null;
  timestamp: string | null;
  role: string | null;
  text: string | null;
  content_type: string | null;
  is_meta: number;
  visibility: 'visible';
  model: string | null;
  is_sidechain: number;
  agent_id: string | null;
  input_tokens: number | null;
  output_tokens: number | null;
  cwd: string | null;
  skill: string | null;
  turn_duration_ms: number | null;
  source: string | null;
  harness_kind: string | null;
  tool_calls: AssembledToolCall[];
  _thinking: string | null;
  _skillMd: string | null;
}

export interface AssembledSummary {
  id: string;
  session_id: string;
  timestamp: string | null;
  source: string | null;
  content: string | null;
  visibility: 'visible';
  input_tokens: number | null;
  output_tokens: number | null;
}

export interface AssembledSessionDetail {
  session: SessionMetadata | null;
  messages: AssembledMessage[];
  subagents: RawSubagentRow[];
  workflows: AssembledWorkflow[];
  summaries: AssembledSummary[];
}

export interface SyncReadyMemoryRecord {
  id: string;
  body: string | null;
  updated_at: string | null;
  deleted_at: string | null;
  deleted_reason: string | null;
  session_id: string | null;
  session_title: string | null;
  project: string | null;
  message_start: string | null;
  message_end: string | null;
  path: string | null;
  anchors: string[];
  summary: string | null;
  created_at: string | null;
  body_source: 'inline' | 'file' | 'missing';
}

export interface SettingsSnapshot {
  paths: ObeliskPaths;
  dbExists: boolean;
  dbSizeBytes: number;
  walExists: boolean;
  walSizeBytes: number;
  spotlightExcluded: boolean;
  autoRefresh: boolean;
  editorScheme: string;
  configuredRootsCount: number;
  providerRootsSummary: Array<{ provider: string; paths: string[] }>;
  pragmas: {
    busy_timeout: number;
    cache_size: number;
    mmap_size: number;
    query_only: number;
  } | null;
}

export interface UiEvent {
  kind: number;
  arg: number;
  text: string;
}

export interface BuildStatusSnapshot {
  state: number;
  exitCode: number;
  output: string;
}

export interface FormattedTimelineRow {
  uuid: string;
  badge: string;
  meta: string;
  preview: string;
  isError: boolean;
  detailText: string;
  referencedPath: string | null;
  cwd: string | null;
  subagentId: string | null;
}
