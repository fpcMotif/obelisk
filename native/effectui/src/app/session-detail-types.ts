// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Schema from "effect/Schema"
import { SessionSummarySchema } from "./schemas.js"

/**
 * Canonical ADR-0007 Session Detail projection schemas and types.
 *
 * Produced purely in platform-free TypeScript from `SessionRowsResult` or
 * `SubagentRowsResult` with zero provider branching and zero message-text
 * heuristic parsing.
 */

export const DiffLineKindSchema = Schema.Literals(["context", "add", "del", "header"])
export type DiffLineKind = typeof DiffLineKindSchema.Type

export const DiffLineSchema = Schema.Struct({
  kind: DiffLineKindSchema,
  old_line: Schema.NullOr(Schema.Number),
  new_line: Schema.NullOr(Schema.Number),
  text: Schema.String
})
export type DiffLine = typeof DiffLineSchema.Type

export const DiffBlockKindSchema = Schema.Literals(["old_new", "unified"])
export type DiffBlockKind = typeof DiffBlockKindSchema.Type

export const DiffBlockSchema = Schema.Struct({
  kind: DiffBlockKindSchema,
  file_path: Schema.NullOr(Schema.String),
  additions: Schema.Number,
  deletions: Schema.Number,
  lines: Schema.Array(DiffLineSchema)
})
export type DiffBlock = typeof DiffBlockSchema.Type

export const AssembledToolResultSchema = Schema.Struct({
  tool_use_id: Schema.String,
  message_uuid: Schema.NullOr(Schema.String),
  content: Schema.NullOr(Schema.String),
  file_path: Schema.NullOr(Schema.String),
  is_error: Schema.Boolean
})
export type AssembledToolResult = typeof AssembledToolResultSchema.Type

export const AssembledSubagentRefSchema = Schema.Struct({
  agent_id: Schema.String,
  agent_type: Schema.NullOr(Schema.String),
  description: Schema.NullOr(Schema.String),
  duration_ms: Schema.NullOr(Schema.Number),
  total_tokens: Schema.NullOr(Schema.Number)
})
export type AssembledSubagentRef = typeof AssembledSubagentRefSchema.Type

export const AssembledWorkflowAgentSchema = Schema.Struct({
  agent_id: Schema.String,
  phase: Schema.NullOr(Schema.String),
  label: Schema.NullOr(Schema.String),
  model: Schema.NullOr(Schema.String),
  state: Schema.NullOr(Schema.String),
  tokens: Schema.NullOr(Schema.Number),
  duration_ms: Schema.NullOr(Schema.Number),
  tool_calls: Schema.NullOr(Schema.Number)
})
export type AssembledWorkflowAgent = typeof AssembledWorkflowAgentSchema.Type

export const AssembledWorkflowSchema = Schema.Struct({
  run_id: Schema.String,
  parent_tool_use_id: Schema.NullOr(Schema.String),
  task_id: Schema.NullOr(Schema.String),
  workflow_name: Schema.NullOr(Schema.String),
  status: Schema.NullOr(Schema.String),
  script: Schema.NullOr(Schema.String),
  result_json: Schema.NullOr(Schema.String),
  timestamp: Schema.NullOr(Schema.String),
  agent_count: Schema.Number,
  duration_ms: Schema.NullOr(Schema.Number),
  total_tokens: Schema.NullOr(Schema.Number),
  agents: Schema.Array(AssembledWorkflowAgentSchema)
})
export type AssembledWorkflow = typeof AssembledWorkflowSchema.Type

export const ToolPresentationSchema = Schema.Literals(["default", "skill"])
export type ToolPresentation = typeof ToolPresentationSchema.Type

export const AssembledToolCallSchema = Schema.Struct({
  id: Schema.String,
  name: Schema.String,
  presentation: ToolPresentationSchema,
  input_json: Schema.NullOr(Schema.String),
  file_path: Schema.NullOr(Schema.String),
  input_summary: Schema.NullOr(Schema.String),
  diff: Schema.NullOr(DiffBlockSchema),
  result: Schema.NullOr(AssembledToolResultSchema),
  subagent: Schema.NullOr(AssembledSubagentRefSchema),
  workflow: Schema.NullOr(AssembledWorkflowSchema)
})
export type AssembledToolCall = typeof AssembledToolCallSchema.Type

export const AssembledMessageSchema = Schema.Struct({
  uuid: Schema.String,
  session_id: Schema.NullOr(Schema.String),
  type: Schema.String,
  role: Schema.NullOr(Schema.String),
  timestamp: Schema.NullOr(Schema.String),
  text: Schema.NullOr(Schema.String),
  content_type: Schema.NullOr(Schema.String),
  is_meta: Schema.Number,
  model: Schema.NullOr(Schema.String),
  is_sidechain: Schema.Number,
  agent_id: Schema.NullOr(Schema.String),
  input_tokens: Schema.NullOr(Schema.Number),
  output_tokens: Schema.NullOr(Schema.Number),
  cwd: Schema.NullOr(Schema.String),
  skill: Schema.NullOr(Schema.String),
  turn_duration_ms: Schema.NullOr(Schema.Number),
  harness_kind: Schema.NullOr(Schema.String),
  thinking: Schema.NullOr(Schema.String),
  skill_markdown: Schema.NullOr(Schema.String),
  tool_calls: Schema.Array(AssembledToolCallSchema)
})
export type AssembledMessage = typeof AssembledMessageSchema.Type

export const AssembledSummarySchema = Schema.Struct({
  id: Schema.String,
  timestamp: Schema.NullOr(Schema.String),
  content: Schema.NullOr(Schema.String),
  input_tokens: Schema.NullOr(Schema.Number),
  output_tokens: Schema.NullOr(Schema.Number)
})
export type AssembledSummary = typeof AssembledSummarySchema.Type

export const AssembledSessionDetailSchema = Schema.Struct({
  session: Schema.NullOr(SessionSummarySchema),
  messages: Schema.Array(AssembledMessageSchema),
  subagents: Schema.Array(AssembledSubagentRefSchema),
  workflows: Schema.Array(AssembledWorkflowSchema),
  summaries: Schema.Array(AssembledSummarySchema),
  total_visible_messages: Schema.Number,
  truncated: Schema.Boolean
})
export type AssembledSessionDetail = typeof AssembledSessionDetailSchema.Type

export const AssembledSubagentDetailSchema = Schema.Struct({
  agent_id: Schema.String,
  messages: Schema.Array(AssembledMessageSchema)
})
export type AssembledSubagentDetail = typeof AssembledSubagentDetailSchema.Type
