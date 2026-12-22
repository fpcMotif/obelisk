// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Schema from "effect/Schema"

/**
 * Wire DTO schemas shared 1:1 between the platform-free TypeScript app,
 * in-memory/fixture SQLite test hosts, and the macOS Swift `libsqlite3` +
 * `FSEvents` service layer.
 *
 * Every optional wire field uses explicit `NullOr` (`null` over JSON, never
 * `undefined`) so strict JSON host bridges validate deterministically.
 */

export const StorageLayoutSchema = Schema.Literals(["custom", "legacy", "xdg"])
export type StorageLayout = typeof StorageLayoutSchema.Type

export const EditorSchemeSchema = Schema.Literals([
  "vscode",
  "vscode-insiders",
  "cursor",
  "windsurf",
  "zed"
])
export type EditorScheme = typeof EditorSchemeSchema.Type

export const SqlitePragmasSchema = Schema.Struct({
  journal_mode: Schema.String,
  busy_timeout: Schema.Number,
  cache_size: Schema.Number,
  mmap_size: Schema.Number,
  query_only: Schema.Number
})
export type SqlitePragmas = typeof SqlitePragmasSchema.Type

export const SettingsBootstrapSchema = Schema.Struct({
  layout: StorageLayoutSchema,
  data_dir: Schema.String,
  config_dir: Schema.String,
  db_path: Schema.String,
  db_exists: Schema.Boolean,
  db_size_bytes: Schema.Number,
  wal_size_bytes: Schema.Number,
  settings_path: Schema.String,
  writer_lock_path: Schema.String,
  spotlight_excluded: Schema.Boolean,
  editor_scheme: EditorSchemeSchema,
  sqlite_pragmas: SqlitePragmasSchema,
  settings_error: Schema.NullOr(Schema.String)
})
export type SettingsBootstrap = typeof SettingsBootstrapSchema.Type

export const SessionSummarySchema = Schema.Struct({
  id: Schema.String,
  title: Schema.NullOr(Schema.String),
  project: Schema.NullOr(Schema.String),
  project_path: Schema.NullOr(Schema.String),
  started_at: Schema.NullOr(Schema.String),
  ended_at: Schema.NullOr(Schema.String),
  git_branch: Schema.NullOr(Schema.String),
  version: Schema.NullOr(Schema.String),
  message_count: Schema.Number,
  jsonl_path: Schema.NullOr(Schema.String),
  source: Schema.String,
  fts_snippet: Schema.NullOr(Schema.String)
})
export type SessionSummary = typeof SessionSummarySchema.Type

export const ProjectFacetSchema = Schema.Struct({
  project: Schema.String,
  project_path: Schema.NullOr(Schema.String),
  session_count: Schema.Number,
  last_active: Schema.NullOr(Schema.String)
})
export type ProjectFacet = typeof ProjectFacetSchema.Type

export const FacetsInputSchema = Schema.Struct({
  source: Schema.String
})
export type FacetsInput = typeof FacetsInputSchema.Type

export const FacetsResultSchema = Schema.Struct({
  sources: Schema.Array(Schema.String),
  projects: Schema.Array(ProjectFacetSchema),
  total_sessions: Schema.Number,
  quiet_sessions: Schema.Number,
  active_memories: Schema.Number,
  archived_memories: Schema.Number
})
export type FacetsResult = typeof FacetsResultSchema.Type

export const CatalogueInputSchema = Schema.Struct({
  query: Schema.String,
  source: Schema.String,
  project: Schema.String,
  quiet: Schema.Boolean,
  limit: Schema.Number,
  offset: Schema.Number
})
export type CatalogueInput = typeof CatalogueInputSchema.Type

export const CatalogueResultSchema = Schema.Struct({
  sessions: Schema.Array(SessionSummarySchema),
  total_count: Schema.Number,
  quiet_count: Schema.Number,
  has_more: Schema.Boolean
})
export type CatalogueResult = typeof CatalogueResultSchema.Type

export const MessageRowSchema = Schema.Struct({
  uuid: Schema.String,
  session_id: Schema.NullOr(Schema.String),
  type: Schema.NullOr(Schema.String),
  parent_uuid: Schema.NullOr(Schema.String),
  timestamp: Schema.NullOr(Schema.String),
  role: Schema.NullOr(Schema.String),
  text: Schema.NullOr(Schema.String),
  content_type: Schema.NullOr(Schema.String),
  is_meta: Schema.NullOr(Schema.Number),
  visibility: Schema.NullOr(Schema.String),
  model: Schema.NullOr(Schema.String),
  is_sidechain: Schema.NullOr(Schema.Number),
  agent_id: Schema.NullOr(Schema.String),
  input_tokens: Schema.NullOr(Schema.Number),
  output_tokens: Schema.NullOr(Schema.Number),
  cwd: Schema.NullOr(Schema.String),
  skill: Schema.NullOr(Schema.String),
  turn_duration_ms: Schema.NullOr(Schema.Number),
  source: Schema.NullOr(Schema.String),
  harness_kind: Schema.NullOr(Schema.String)
})
export type MessageRow = typeof MessageRowSchema.Type

export const ToolCallRowSchema = Schema.Struct({
  id: Schema.String,
  message_uuid: Schema.NullOr(Schema.String),
  session_id: Schema.NullOr(Schema.String),
  name: Schema.NullOr(Schema.String),
  presentation: Schema.NullOr(Schema.String),
  input_json: Schema.NullOr(Schema.String),
  file_path: Schema.NullOr(Schema.String)
})
export type ToolCallRow = typeof ToolCallRowSchema.Type

export const ToolResultRowSchema = Schema.Struct({
  tool_use_id: Schema.String,
  message_uuid: Schema.NullOr(Schema.String),
  session_id: Schema.NullOr(Schema.String),
  content: Schema.NullOr(Schema.String),
  file_path: Schema.NullOr(Schema.String),
  is_error: Schema.NullOr(Schema.Number)
})
export type ToolResultRow = typeof ToolResultRowSchema.Type

export const SubagentRowSchema = Schema.Struct({
  agent_id: Schema.String,
  session_id: Schema.NullOr(Schema.String),
  parent_tool_use_id: Schema.NullOr(Schema.String),
  agent_type: Schema.NullOr(Schema.String),
  description: Schema.NullOr(Schema.String),
  duration_ms: Schema.NullOr(Schema.Number),
  total_tokens: Schema.NullOr(Schema.Number)
})
export type SubagentRow = typeof SubagentRowSchema.Type

export const WorkflowRowSchema = Schema.Struct({
  run_id: Schema.String,
  session_id: Schema.NullOr(Schema.String),
  parent_tool_use_id: Schema.NullOr(Schema.String),
  task_id: Schema.NullOr(Schema.String),
  script: Schema.NullOr(Schema.String),
  result_json: Schema.NullOr(Schema.String),
  timestamp: Schema.NullOr(Schema.String),
  agent_count: Schema.NullOr(Schema.Number),
  duration_ms: Schema.NullOr(Schema.Number),
  total_tokens: Schema.NullOr(Schema.Number),
  status: Schema.NullOr(Schema.String),
  workflow_name: Schema.NullOr(Schema.String)
})
export type WorkflowRow = typeof WorkflowRowSchema.Type

export const WorkflowAgentRowSchema = Schema.Struct({
  agent_id: Schema.String,
  run_id: Schema.NullOr(Schema.String),
  session_id: Schema.NullOr(Schema.String),
  agent_type: Schema.NullOr(Schema.String),
  description: Schema.NullOr(Schema.String),
  phase: Schema.NullOr(Schema.String),
  label: Schema.NullOr(Schema.String),
  model: Schema.NullOr(Schema.String),
  state: Schema.NullOr(Schema.String),
  duration_ms: Schema.NullOr(Schema.Number),
  tokens: Schema.NullOr(Schema.Number),
  tool_calls: Schema.NullOr(Schema.Number)
})
export type WorkflowAgentRow = typeof WorkflowAgentRowSchema.Type

export const SummaryRowSchema = Schema.Struct({
  id: Schema.String,
  session_id: Schema.NullOr(Schema.String),
  timestamp: Schema.NullOr(Schema.String),
  source: Schema.NullOr(Schema.String),
  content: Schema.NullOr(Schema.String),
  visibility: Schema.NullOr(Schema.String),
  input_tokens: Schema.NullOr(Schema.Number),
  output_tokens: Schema.NullOr(Schema.Number)
})
export type SummaryRow = typeof SummaryRowSchema.Type

export const SessionRowsInputSchema = Schema.Struct({
  sessionId: Schema.String,
  limit: Schema.NullOr(Schema.Number)
})
export type SessionRowsInput = typeof SessionRowsInputSchema.Type

export const SessionRowsResultSchema = Schema.Struct({
  session: Schema.NullOr(SessionSummarySchema),
  messages: Schema.Array(MessageRowSchema),
  tool_calls: Schema.Array(ToolCallRowSchema),
  tool_results: Schema.Array(ToolResultRowSchema),
  subagents: Schema.Array(SubagentRowSchema),
  workflows: Schema.Array(WorkflowRowSchema),
  workflow_agents: Schema.Array(WorkflowAgentRowSchema),
  summaries: Schema.Array(SummaryRowSchema),
  total_visible_messages: Schema.Number,
  truncated: Schema.Boolean
})
export type SessionRowsResult = typeof SessionRowsResultSchema.Type

export const SubagentRowsInputSchema = Schema.Struct({
  agentId: Schema.String
})
export type SubagentRowsInput = typeof SubagentRowsInputSchema.Type

export const SubagentRowsResultSchema = Schema.Struct({
  agent_id: Schema.String,
  messages: Schema.Array(MessageRowSchema),
  tool_calls: Schema.Array(ToolCallRowSchema),
  tool_results: Schema.Array(ToolResultRowSchema)
})
export type SubagentRowsResult = typeof SubagentRowsResultSchema.Type

/**
 * Stage 1 Sync-Ready Memory Record contract (Issue #1 Track 3):
 * Carries stable `id`, inline markdown `body`, monotonic `updated_at`, and
 * `deleted_at` tombstone while remaining 100% backward-compatible with stock
 * 11-column Obelisk SQLite databases via `PRAGMA table_info(memories)` and
 * validated file fallback.
 */
export const MemoryRecordSchema = Schema.Struct({
  id: Schema.String,
  body: Schema.NullOr(Schema.String),
  updated_at: Schema.NullOr(Schema.String),
  deleted_at: Schema.NullOr(Schema.String),
  deleted_reason: Schema.NullOr(Schema.String),
  session_id: Schema.NullOr(Schema.String),
  session_title: Schema.NullOr(Schema.String),
  project: Schema.NullOr(Schema.String),
  message_start: Schema.NullOr(Schema.String),
  message_end: Schema.NullOr(Schema.String),
  path: Schema.NullOr(Schema.String),
  anchors: Schema.NullOr(Schema.String),
  summary: Schema.NullOr(Schema.String),
  created_at: Schema.NullOr(Schema.String)
})
export type MemoryRecord = typeof MemoryRecordSchema.Type

export const MemoriesInputSchema = Schema.Struct({
  query: Schema.String,
  includeArchived: Schema.Boolean,
  limit: Schema.Number
})
export type MemoriesInput = typeof MemoriesInputSchema.Type

export const MemoriesResultSchema = Schema.Struct({
  memories: Schema.Array(MemoryRecordSchema),
  active_count: Schema.Number,
  archived_count: Schema.Number
})
export type MemoriesResult = typeof MemoriesResultSchema.Type

export const MemoryBodyInputSchema = Schema.Struct({
  id: Schema.String
})
export type MemoryBodyInput = typeof MemoryBodyInputSchema.Type

export const MemoryBodySourceSchema = Schema.Literals(["inline", "file", "missing"])
export type MemoryBodySource = typeof MemoryBodySourceSchema.Type

export const MemoryBodyResultSchema = Schema.Struct({
  id: Schema.String,
  body: Schema.NullOr(Schema.String),
  resolved_from: MemoryBodySourceSchema
})
export type MemoryBodyResult = typeof MemoryBodyResultSchema.Type

export const RevealPathInputSchema = Schema.Struct({
  path: Schema.String,
  sessionId: Schema.NullOr(Schema.String)
})
export type RevealPathInput = typeof RevealPathInputSchema.Type

export const OpenFileRefInputSchema = Schema.Struct({
  path: Schema.String,
  sessionId: Schema.NullOr(Schema.String),
  memoryId: Schema.NullOr(Schema.String),
  line: Schema.NullOr(Schema.Number),
  column: Schema.NullOr(Schema.Number)
})
export type OpenFileRefInput = typeof OpenFileRefInputSchema.Type

export const ActionResultSchema = Schema.Struct({
  ok: Schema.Boolean,
  message: Schema.NullOr(Schema.String),
  error: Schema.NullOr(Schema.String)
})
export type ActionResult = typeof ActionResultSchema.Type

export const BuildResultSchema = Schema.Struct({
  ok: Schema.Boolean,
  db: Schema.NullOr(Schema.String),
  error: Schema.NullOr(Schema.String),
  duration_ms: Schema.Number
})
export type BuildResult = typeof BuildResultSchema.Type

export const SpotlightInputSchema = Schema.Struct({
  excluded: Schema.Boolean
})
export type SpotlightInput = typeof SpotlightInputSchema.Type

export const SpotlightResultSchema = Schema.Struct({
  excluded: Schema.Boolean,
  marker_path: Schema.String,
  error: Schema.NullOr(Schema.String)
})
export type SpotlightResult = typeof SpotlightResultSchema.Type

export const WaitDatabaseChangeInputSchema = Schema.Struct({
  sinceRevision: Schema.Number
})
export type WaitDatabaseChangeInput = typeof WaitDatabaseChangeInputSchema.Type

export const DatabaseChangeResultSchema = Schema.Struct({
  revision: Schema.Number
})
export type DatabaseChangeResult = typeof DatabaseChangeResultSchema.Type
