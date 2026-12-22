// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type {
  MessageRow,
  SessionRowsResult,
  SubagentRow,
  SubagentRowsResult,
  SummaryRow,
  ToolCallRow,
  ToolResultRow,
  WorkflowAgentRow,
  WorkflowRow
} from "./schemas.js"
import type {
  AssembledMessage,
  AssembledSessionDetail,
  AssembledSubagentDetail,
  AssembledSubagentRef,
  AssembledSummary,
  AssembledToolCall,
  AssembledToolResult,
  AssembledWorkflow,
  AssembledWorkflowAgent,
  DiffBlock,
  DiffLine
} from "./session-detail-types.js"

/**
 * Canonical ADR-0007 Session & Subagent Detail Assembler.
 *
 * Purely structural projection from persisted/canonical rows into assembled
 * timeline records:
 * - Zero provider branching (`source` is never inspected).
 * - Zero message-text heuristic parsing (never parses `<system-reminder>` or
 *   XML/HTML tags out of `message.text`).
 * - Tool names are display data only (`presentation === "skill"` is the sole
 *   canonical signal for standalone skill folding).
 */

const MAX_DIFF_CONTEXT_LINES = 6
const MAX_INPUT_SUMMARY_CHARS = 120

type CanonicalVisibility = "visible" | "inactive" | "hidden"

function canonicalVisibility(value: string | null | undefined): CanonicalVisibility {
  if (value === null || value === undefined || value === "visible") return "visible"
  if (value === "inactive") return "inactive"
  return "hidden"
}

function nonEmptyString(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}

function toSingleLineSummary(value: string): string | null {
  const collapsed = value.replace(/\s+/g, " ").trim()
  if (collapsed.length === 0) return null
  if (collapsed.length <= MAX_INPUT_SUMMARY_CHARS) return collapsed
  return `${collapsed.slice(0, MAX_INPUT_SUMMARY_CHARS - 1)}…`
}

function splitDiffLines(text: string): string[] {
  if (text.length === 0) return []
  return text.replace(/\r\n/g, "\n").split("\n")
}

/** @internal Exported for tests. */
export function computeOldNewDiff(
  oldStr: string,
  newStr: string,
  filePath: string | null
): DiffBlock {
  const oldLines = splitDiffLines(oldStr)
  const newLines = splitDiffLines(newStr)

  let prefix = 0
  while (
    prefix < oldLines.length &&
    prefix < newLines.length &&
    oldLines[prefix] === newLines[prefix]
  ) {
    prefix++
  }

  let suffix = 0
  while (
    suffix < oldLines.length - prefix &&
    suffix < newLines.length - prefix &&
    oldLines[oldLines.length - 1 - suffix] === newLines[newLines.length - 1 - suffix]
  ) {
    suffix++
  }

  const deletions = oldLines.length - prefix - suffix
  const additions = newLines.length - prefix - suffix
  const lines: DiffLine[] = []

  if (deletions === 0 && additions === 0) {
    const shown = Math.min(prefix, MAX_DIFF_CONTEXT_LINES)
    for (let index = 0; index < shown; index++) {
      lines.push({
        kind: "context",
        old_line: index + 1,
        new_line: index + 1,
        text: oldLines[index] ?? ""
      })
    }
    if (prefix > MAX_DIFF_CONTEXT_LINES) {
      lines.push({
        kind: "header",
        old_line: null,
        new_line: null,
        text: `⋯ ${prefix - MAX_DIFF_CONTEXT_LINES} unchanged lines ⋯`
      })
    }
    return {
      kind: "old_new",
      file_path: filePath,
      additions: 0,
      deletions: 0,
      lines
    }
  }

  if (prefix > MAX_DIFF_CONTEXT_LINES) {
    const hiddenLeading = prefix - MAX_DIFF_CONTEXT_LINES
    lines.push({
      kind: "header",
      old_line: null,
      new_line: null,
      text: `⋯ ${hiddenLeading} unchanged lines ⋯`
    })
    for (let index = hiddenLeading; index < prefix; index++) {
      lines.push({
        kind: "context",
        old_line: index + 1,
        new_line: index + 1,
        text: oldLines[index] ?? ""
      })
    }
  } else {
    for (let index = 0; index < prefix; index++) {
      lines.push({
        kind: "context",
        old_line: index + 1,
        new_line: index + 1,
        text: oldLines[index] ?? ""
      })
    }
  }

  for (let index = prefix; index < oldLines.length - suffix; index++) {
    lines.push({
      kind: "del",
      old_line: index + 1,
      new_line: null,
      text: oldLines[index] ?? ""
    })
  }

  for (let index = prefix; index < newLines.length - suffix; index++) {
    lines.push({
      kind: "add",
      old_line: null,
      new_line: index + 1,
      text: newLines[index] ?? ""
    })
  }

  if (suffix > MAX_DIFF_CONTEXT_LINES) {
    for (let offset = 0; offset < MAX_DIFF_CONTEXT_LINES; offset++) {
      const oldIdx = oldLines.length - suffix + offset
      const newIdx = newLines.length - suffix + offset
      lines.push({
        kind: "context",
        old_line: oldIdx + 1,
        new_line: newIdx + 1,
        text: oldLines[oldIdx] ?? ""
      })
    }
    const hiddenTrailing = suffix - MAX_DIFF_CONTEXT_LINES
    lines.push({
      kind: "header",
      old_line: null,
      new_line: null,
      text: `⋯ ${hiddenTrailing} unchanged lines ⋯`
    })
  } else {
    for (let offset = 0; offset < suffix; offset++) {
      const oldIdx = oldLines.length - suffix + offset
      const newIdx = newLines.length - suffix + offset
      lines.push({
        kind: "context",
        old_line: oldIdx + 1,
        new_line: newIdx + 1,
        text: oldLines[oldIdx] ?? ""
      })
    }
  }

  return {
    kind: "old_new",
    file_path: filePath,
    additions,
    deletions,
    lines
  }
}

function hasUnifiedPatchMarkers(text: string): boolean {
  if (
    /^\*\*\* (?:Begin Patch|Update File:|Add File:|Delete File:)/m.test(text) ||
    /^@@ /m.test(text)
  ) {
    return true
  }
  return /^--- \S/m.test(text) && /^\+\+\+ \S/m.test(text)
}

function cleanUnifiedHeaderPath(rawPath: string, stripPrefix: "a/" | "b/"): string | null {
  const withoutTimestamp = rawPath.split("\t")[0]?.trim() ?? ""
  if (withoutTimestamp.length === 0 || withoutTimestamp === "/dev/null") return null
  if (withoutTimestamp.startsWith(stripPrefix)) {
    return withoutTimestamp.slice(stripPrefix.length) || null
  }
  return withoutTimestamp
}

const UNIFIED_HUNK_HEADER_RE = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/

/** @internal Exported for tests. */
export function parseUnifiedPatch(
  patchText: string,
  fallbackFilePath: string | null = null
): DiffBlock | null {
  const normalized = patchText.replace(/\r\n/g, "\n")
  if (!hasUnifiedPatchMarkers(normalized)) return null

  const rawLines = normalized.split("\n")
  if (normalized.endsWith("\n") && rawLines[rawLines.length - 1] === "") {
    rawLines.pop()
  }

  let detectedFilePath: string | null = null
  let fallbackMinusPath: string | null = null
  let currentOldLine: number | null = null
  let currentNewLine: number | null = null
  let additions = 0
  let deletions = 0
  const lines: DiffLine[] = []

  for (const line of rawLines) {
    if (line.startsWith("*** ")) {
      if (line.startsWith("*** Update File:")) {
        const target = line.slice("*** Update File:".length).trim()
        if (detectedFilePath === null && target.length > 0) detectedFilePath = target
        currentOldLine = null
        currentNewLine = null
      } else if (line.startsWith("*** Add File:")) {
        const target = line.slice("*** Add File:".length).trim()
        if (detectedFilePath === null && target.length > 0) detectedFilePath = target
        currentOldLine = null
        currentNewLine = 1
      } else if (line.startsWith("*** Delete File:")) {
        const target = line.slice("*** Delete File:".length).trim()
        if (detectedFilePath === null && target.length > 0) detectedFilePath = target
        currentOldLine = 1
        currentNewLine = null
      }
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line.startsWith("diff --git ")) {
      const bIdx = line.lastIndexOf(" b/")
      if (detectedFilePath === null && bIdx !== -1) {
        const candidate = line.slice(bIdx + 3).trim()
        if (candidate.length > 0) detectedFilePath = candidate
      }
      currentOldLine = null
      currentNewLine = null
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line.startsWith("--- ")) {
      const cleaned = cleanUnifiedHeaderPath(line.slice(4), "a/")
      if (fallbackMinusPath === null && cleaned !== null) fallbackMinusPath = cleaned
      currentOldLine = null
      currentNewLine = null
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line.startsWith("+++ ")) {
      const cleaned = cleanUnifiedHeaderPath(line.slice(4), "b/")
      if (detectedFilePath === null && cleaned !== null) detectedFilePath = cleaned
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line === "+++" || line === "---" || line === "***") {
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line === "@@" || line.startsWith("@@ ")) {
      const match = UNIFIED_HUNK_HEADER_RE.exec(line)
      if (match && match[1] !== undefined && match[2] !== undefined) {
        currentOldLine = Number.parseInt(match[1], 10)
        currentNewLine = Number.parseInt(match[2], 10)
      } else {
        currentOldLine = null
        currentNewLine = null
      }
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (
      line.startsWith("index ") ||
      line.startsWith("new file mode ") ||
      line.startsWith("deleted file mode ") ||
      line.startsWith("similarity index ") ||
      line.startsWith("rename from ") ||
      line.startsWith("rename to ") ||
      line.startsWith("\\ No newline")
    ) {
      lines.push({ kind: "header", old_line: null, new_line: null, text: line })
      continue
    }

    if (line.startsWith("+") && !line.startsWith("+++")) {
      additions++
      const newLine = currentNewLine
      if (currentNewLine !== null) currentNewLine++
      lines.push({ kind: "add", old_line: null, new_line: newLine, text: line })
      continue
    }

    if (line.startsWith("-") && !line.startsWith("---")) {
      deletions++
      const oldLine = currentOldLine
      if (currentOldLine !== null) currentOldLine++
      lines.push({ kind: "del", old_line: oldLine, new_line: null, text: line })
      continue
    }

    const oldLine = currentOldLine
    const newLine = currentNewLine
    if (currentOldLine !== null) currentOldLine++
    if (currentNewLine !== null) currentNewLine++
    lines.push({ kind: "context", old_line: oldLine, new_line: newLine, text: line })
  }

  return {
    kind: "unified",
    file_path: fallbackFilePath ?? detectedFilePath ?? fallbackMinusPath ?? null,
    additions,
    deletions,
    lines
  }
}

function extractOldNewPair(
  obj: Record<string, unknown>
): { readonly oldStr: string; readonly newStr: string } | null {
  if (typeof obj["old_string"] === "string" && typeof obj["new_string"] === "string") {
    return { oldStr: obj["old_string"], newStr: obj["new_string"] }
  }
  if (typeof obj["oldText"] === "string" && typeof obj["newText"] === "string") {
    return { oldStr: obj["oldText"], newStr: obj["newText"] }
  }
  if (typeof obj["old_str"] === "string" && typeof obj["new_str"] === "string") {
    return { oldStr: obj["old_str"], newStr: obj["new_str"] }
  }
  return null
}

function computeMultiEditDiff(
  edits: ReadonlyArray<unknown>,
  filePath: string | null
): DiffBlock | null {
  const pairs: Array<{ readonly oldStr: string; readonly newStr: string }> = []
  for (const item of edits) {
    if (!isPlainObject(item)) continue
    const pair = extractOldNewPair(item)
    if (pair !== null) pairs.push(pair)
  }
  if (pairs.length === 0) return null
  if (pairs.length === 1 && pairs[0] !== undefined) {
    return computeOldNewDiff(pairs[0].oldStr, pairs[0].newStr, filePath)
  }
  let additions = 0
  let deletions = 0
  const lines: DiffLine[] = []
  for (let index = 0; index < pairs.length; index++) {
    const pair = pairs[index]
    if (!pair) continue
    lines.push({
      kind: "header",
      old_line: null,
      new_line: null,
      text: `@@ edit ${index + 1} @@`
    })
    const block = computeOldNewDiff(pair.oldStr, pair.newStr, filePath)
    additions += block.additions
    deletions += block.deletions
    lines.push(...block.lines)
  }
  return {
    kind: "old_new",
    file_path: filePath,
    additions,
    deletions,
    lines
  }
}

const SUMMARY_SKIP_BLOB_KEYS = new Set([
  "content",
  "old_string",
  "new_string",
  "oldText",
  "newText",
  "old_str",
  "new_str",
  "patch",
  "diff"
])

function deriveInputSummary(
  parsed: unknown,
  parsedObj: Record<string, unknown> | null,
  filePath: string | null,
  diff: DiffBlock | null,
  rawInput: string | null
): string | null {
  if (parsedObj !== null) {
    const cmdValue = parsedObj["command"] ?? parsedObj["cmd"]
    if (typeof cmdValue === "string") {
      const summary = toSingleLineSummary(cmdValue)
      if (summary !== null) return summary
    } else if (Array.isArray(cmdValue) && cmdValue.every((part) => typeof part === "string")) {
      const summary = toSingleLineSummary(cmdValue.join(" "))
      if (summary !== null) return summary
    }

    const priorityKeys = [
      "pattern",
      "query",
      "skill",
      "file_path",
      "path",
      "filePath",
      "url",
      "description",
      "prompt",
      "name",
      "title"
    ]
    for (const key of priorityKeys) {
      const val = parsedObj[key]
      if (typeof val === "string") {
        const summary = toSingleLineSummary(val)
        if (summary !== null) return summary
      }
    }

    if (filePath !== null) {
      const summary = toSingleLineSummary(filePath)
      if (summary !== null) return summary
    }

    const keys = Object.keys(parsedObj)
    for (const key of keys) {
      if (SUMMARY_SKIP_BLOB_KEYS.has(key)) continue
      const val = parsedObj[key]
      if (typeof val === "string") {
        const summary = toSingleLineSummary(val)
        if (summary !== null) return summary
      }
    }

    if (keys.length === 0) return null
    return toSingleLineSummary(JSON.stringify(parsedObj))
  }

  if (typeof parsed === "string") {
    if (diff !== null && filePath !== null) {
      return toSingleLineSummary(filePath)
    }
    return toSingleLineSummary(parsed)
  }

  if (filePath !== null) return toSingleLineSummary(filePath)
  if (rawInput !== null) return toSingleLineSummary(rawInput)
  return null
}

function extractToolPresentationData(tc: ToolCallRow): {
  readonly file_path: string | null
  readonly input_summary: string | null
  readonly diff: DiffBlock | null
} {
  const rawInput = tc.input_json
  let parsed: unknown = undefined
  if (rawInput !== null && rawInput.length > 0) {
    try {
      parsed = JSON.parse(rawInput)
    } catch {
      // Raw non-JSON or truncated input_json: inspect as raw text without failing assembly.
      parsed = rawInput
    }
  }

  const parsedObj = isPlainObject(parsed) ? parsed : null
  const explicitFilePath =
    nonEmptyString(tc.file_path) ??
    nonEmptyString(parsedObj?.["file_path"]) ??
    nonEmptyString(parsedObj?.["path"]) ??
    nonEmptyString(parsedObj?.["filePath"]) ??
    null

  let diff: DiffBlock | null = null
  if (parsedObj !== null) {
    const pair = extractOldNewPair(parsedObj)
    if (pair !== null) {
      diff = computeOldNewDiff(pair.oldStr, pair.newStr, explicitFilePath)
    } else if (Array.isArray(parsedObj["edits"])) {
      diff = computeMultiEditDiff(parsedObj["edits"], explicitFilePath)
    } else if (typeof parsedObj["patch"] === "string") {
      diff = parseUnifiedPatch(parsedObj["patch"], explicitFilePath)
    } else if (typeof parsedObj["diff"] === "string") {
      diff = parseUnifiedPatch(parsedObj["diff"], explicitFilePath)
    }
  } else if (typeof parsed === "string") {
    diff = parseUnifiedPatch(parsed, explicitFilePath)
  }

  const resolvedFilePath = explicitFilePath ?? diff?.file_path ?? null
  const inputSummary = deriveInputSummary(parsed, parsedObj, resolvedFilePath, diff, rawInput)

  return {
    file_path: resolvedFilePath,
    input_summary: inputSummary,
    diff
  }
}

interface WorkingMessage {
  uuid: string
  session_id: string | null
  type: string
  role: string | null
  parent_uuid: string | null
  timestamp: string | null
  text: string | null
  content_type: string | null
  is_meta: number
  model: string | null
  is_sidechain: number
  agent_id: string | null
  input_tokens: number | null
  output_tokens: number | null
  cwd: string | null
  skill: string | null
  turn_duration_ms: number | null
  harness_kind: string | null
  thinking: string | null
  skill_markdown: string | null
  tool_calls: AssembledToolCall[]
}

function toWorkingMessage(
  row: MessageRow,
  callsByMessageUuid: ReadonlyMap<string, AssembledToolCall[]>
): WorkingMessage {
  const resolvedType = row.type !== null && row.type.length > 0 ? row.type : (row.role ?? "")
  const attachedCalls = callsByMessageUuid.get(row.uuid)
  return {
    uuid: row.uuid,
    session_id: row.session_id ?? null,
    type: resolvedType,
    role: row.role ?? null,
    parent_uuid: row.parent_uuid ?? null,
    timestamp: row.timestamp ?? null,
    text: row.text ?? null,
    content_type: row.content_type ?? null,
    is_meta: row.is_meta ? 1 : 0,
    model: row.model ?? null,
    is_sidechain: row.is_sidechain ? 1 : 0,
    agent_id: row.agent_id ?? null,
    input_tokens: row.input_tokens ?? null,
    output_tokens: row.output_tokens ?? null,
    cwd: row.cwd ?? null,
    skill: row.skill ?? null,
    turn_duration_ms: row.turn_duration_ms ?? null,
    harness_kind: row.harness_kind ?? null,
    thinking: null,
    skill_markdown: null,
    tool_calls: attachedCalls ? [...attachedCalls] : []
  }
}

function finalizeMessage(msg: WorkingMessage): AssembledMessage {
  return {
    uuid: msg.uuid,
    session_id: msg.session_id,
    type: msg.type,
    role: msg.role,
    timestamp: msg.timestamp,
    text: msg.text,
    content_type: msg.content_type,
    is_meta: msg.is_meta,
    model: msg.model,
    is_sidechain: msg.is_sidechain,
    agent_id: msg.agent_id,
    input_tokens: msg.input_tokens,
    output_tokens: msg.output_tokens,
    cwd: msg.cwd,
    skill: msg.skill,
    turn_duration_ms: msg.turn_duration_ms,
    harness_kind: msg.harness_kind,
    thinking: msg.thinking,
    skill_markdown: msg.skill_markdown,
    tool_calls: msg.tool_calls
  }
}

function sortMessagesCanonically(messages: MessageRow[]): MessageRow[] {
  return [...messages].sort((left, right) => {
    const leftTimestamp = left.timestamp ?? ""
    const rightTimestamp = right.timestamp ?? ""
    if (leftTimestamp !== rightTimestamp) {
      return leftTimestamp < rightTimestamp ? -1 : 1
    }
    return left.uuid < right.uuid ? -1 : left.uuid > right.uuid ? 1 : 0
  })
}

function toSubagentRef(row: SubagentRow): AssembledSubagentRef {
  return {
    agent_id: row.agent_id,
    agent_type: row.agent_type ?? null,
    description: row.description ?? null,
    duration_ms: row.duration_ms ?? null,
    total_tokens: row.total_tokens ?? null
  }
}

function assembleWorkflows(
  workflows: ReadonlyArray<WorkflowRow>,
  workflowAgents: ReadonlyArray<WorkflowAgentRow>
): AssembledWorkflow[] {
  const mergedAgentsById = new Map<string, WorkflowAgentRow>()
  for (const row of workflowAgents) {
    const existing = mergedAgentsById.get(row.agent_id)
    if (!existing) {
      mergedAgentsById.set(row.agent_id, row)
    } else {
      mergedAgentsById.set(row.agent_id, {
        agent_id: row.agent_id,
        run_id: row.run_id ?? existing.run_id,
        session_id: row.session_id ?? existing.session_id,
        agent_type: row.agent_type ?? existing.agent_type,
        description: row.description ?? existing.description,
        phase: row.phase ?? existing.phase,
        label: row.label ?? existing.label,
        model: row.model ?? existing.model,
        state: row.state ?? existing.state,
        duration_ms: row.duration_ms ?? existing.duration_ms,
        tokens: row.tokens ?? existing.tokens,
        tool_calls: row.tool_calls ?? existing.tool_calls
      })
    }
  }

  const dedupedAgents = [...mergedAgentsById.values()]

  return workflows.map((wf): AssembledWorkflow => {
    const agents: AssembledWorkflowAgent[] = dedupedAgents
      .filter((agent) => agent.run_id === wf.run_id)
      .map((agent) => ({
        agent_id: agent.agent_id,
        phase: agent.phase ?? null,
        label: agent.label ?? null,
        model: agent.model ?? null,
        state: agent.state ?? null,
        tokens: agent.tokens ?? null,
        duration_ms: agent.duration_ms ?? null,
        tool_calls: agent.tool_calls ?? null
      }))

    return {
      run_id: wf.run_id,
      parent_tool_use_id: wf.parent_tool_use_id ?? null,
      task_id: wf.task_id ?? null,
      workflow_name: wf.workflow_name ?? null,
      status: wf.status ?? null,
      script: wf.script ?? null,
      result_json: wf.result_json ?? null,
      timestamp: wf.timestamp ?? null,
      agent_count: wf.agent_count ?? agents.length,
      duration_ms: wf.duration_ms ?? null,
      total_tokens: wf.total_tokens ?? null,
      agents
    }
  })
}

function assembleSummaries(summaries: ReadonlyArray<SummaryRow>): AssembledSummary[] {
  const result: AssembledSummary[] = []
  for (const row of summaries) {
    if (canonicalVisibility(row.visibility) !== "visible") continue
    result.push({
      id: row.id,
      timestamp: row.timestamp ?? null,
      content: row.content ?? null,
      input_tokens: row.input_tokens ?? null,
      output_tokens: row.output_tokens ?? null
    })
  }
  return result
}

function assembleTimelineMessages(
  sortedVisibleMessages: ReadonlyArray<MessageRow>,
  toolCalls: ReadonlyArray<ToolCallRow>,
  toolResults: ReadonlyArray<ToolResultRow>,
  subagents: ReadonlyArray<SubagentRow>,
  workflows: ReadonlyArray<AssembledWorkflow>
): AssembledMessage[] {
  const visibleMessageUuids = new Set(sortedVisibleMessages.map((m) => m.uuid))
  const visibleToolCalls = toolCalls.filter(
    (tc) => tc.message_uuid !== null && visibleMessageUuids.has(tc.message_uuid)
  )
  const visibleToolResults = toolResults.filter(
    (tr) => tr.message_uuid !== null && visibleMessageUuids.has(tr.message_uuid)
  )
  const visibleCallIds = new Set(visibleToolCalls.map((tc) => tc.id))
  const attachedResultMessageUuids = new Set<string>()
  for (const tr of visibleToolResults) {
    if (tr.message_uuid !== null && visibleCallIds.has(tr.tool_use_id)) {
      attachedResultMessageUuids.add(tr.message_uuid)
    }
  }

  const omitToolResultMessage = (m: WorkingMessage): boolean =>
    m.content_type === "tool_result" &&
    (attachedResultMessageUuids.has(m.uuid) || !m.text)

  const resultsByCallId = new Map<string, AssembledToolResult>()
  for (const tr of visibleToolResults) {
    resultsByCallId.set(tr.tool_use_id, {
      tool_use_id: tr.tool_use_id,
      message_uuid: tr.message_uuid ?? null,
      content: tr.content ?? null,
      file_path: tr.file_path ?? null,
      is_error: Boolean(tr.is_error)
    })
  }

  const subagentsByCallId = new Map<string, AssembledSubagentRef>()
  for (const sa of subagents) {
    if (sa.parent_tool_use_id !== null && sa.parent_tool_use_id.length > 0) {
      subagentsByCallId.set(sa.parent_tool_use_id, toSubagentRef(sa))
    }
  }

  const workflowsByCallId = new Map<string, AssembledWorkflow>()
  for (const wf of workflows) {
    if (wf.parent_tool_use_id !== null && wf.parent_tool_use_id.length > 0) {
      workflowsByCallId.set(wf.parent_tool_use_id, wf)
    }
  }

  // Preserve input `tool_calls` array order (`tc.rowid` order from SQLite).
  const callsByMessageUuid = new Map<string, AssembledToolCall[]>()
  for (const tc of visibleToolCalls) {
    if (tc.message_uuid === null) continue
    const extracted = extractToolPresentationData(tc)
    const assembledCall: AssembledToolCall = {
      id: tc.id,
      name: tc.name ?? "",
      presentation: tc.presentation === "skill" ? "skill" : "default",
      input_json: tc.input_json ?? null,
      file_path: extracted.file_path,
      input_summary: extracted.input_summary,
      diff: extracted.diff,
      result: resultsByCallId.get(tc.id) ?? null,
      subagent: subagentsByCallId.get(tc.id) ?? null,
      workflow: workflowsByCallId.get(tc.id) ?? null
    }
    const existing = callsByMessageUuid.get(tc.message_uuid)
    if (existing) {
      existing.push(assembledCall)
    } else {
      callsByMessageUuid.set(tc.message_uuid, [assembledCall])
    }
  }

  const raw = sortedVisibleMessages.map((row) => toWorkingMessage(row, callsByMessageUuid))
  const rawByUuid = new Map(raw.map((m) => [m.uuid, m]))

  // Pass 1: attach `:think` child messages to their non-thinking assistant parent
  // before sequential output folding, because equal timestamps sort `parent`
  // before `parent:think`.
  const attachedThinking = new Set<string>()
  for (const message of raw) {
    if (message.type !== "assistant" || message.content_type !== "thinking") continue
    const parent = message.parent_uuid !== null ? rawByUuid.get(message.parent_uuid) : undefined
    if (
      parent === undefined ||
      parent.type !== "assistant" ||
      parent.content_type === "thinking" ||
      !message.uuid.startsWith(`${parent.uuid}:think`)
    ) {
      continue
    }
    const chunk = message.text ?? ""
    parent.thinking = parent.thinking ? `${parent.thinking}\n\n${chunk}` : chunk
    attachedThinking.add(message.uuid)
  }

  // Pass 2: sequential folding of thinking, tool_use, skill_instructions, and assistant responses.
  const output: AssembledMessage[] = []
  for (let index = 0; index < raw.length; index++) {
    const message = raw[index]
    if (!message) continue
    if (attachedThinking.has(message.uuid)) continue
    if (omitToolResultMessage(message)) continue

    if (message.type === "assistant" && message.content_type === "thinking") {
      const thinkingParts: string[] = [message.text ?? ""]
      let nextIndex = index + 1
      while (nextIndex < raw.length) {
        const next = raw[nextIndex]
        if (!next) break
        if (attachedThinking.has(next.uuid)) {
          nextIndex++
          continue
        }
        if (next.type === "assistant" && next.content_type === "thinking") {
          thinkingParts.push(next.text ?? "")
          nextIndex++
          continue
        }
        break
      }

      const target = raw[nextIndex]
      if (target && target.type === "assistant" && target.content_type !== "thinking") {
        const foldedThinking = thinkingParts.join("\n\n")
        target.thinking = target.thinking
          ? `${foldedThinking}\n\n${target.thinking}`
          : foldedThinking
        index = nextIndex - 1
        continue
      }

      output.push(
        finalizeMessage({
          ...message,
          text: thinkingParts.join("\n\n"),
          content_type: "thinking"
        })
      )
      index = nextIndex - 1
      continue
    }

    if (message.type === "assistant" && message.content_type === "tool_use") {
      const mergedCalls: AssembledToolCall[] = [...message.tool_calls]
      const merged: WorkingMessage = {
        ...message,
        tool_calls: mergedCalls
      }
      const skillOnly =
        mergedCalls.length === 1 && mergedCalls[0]?.presentation === "skill"

      let nextIndex = index + 1
      while (nextIndex < raw.length) {
        const next = raw[nextIndex]
        if (!next) break
        if (attachedThinking.has(next.uuid)) {
          nextIndex++
          continue
        }
        if (omitToolResultMessage(next)) {
          nextIndex++
          continue
        }
        if (next.content_type === "skill_instructions" && next.text) {
          merged.skill_markdown = next.text
          nextIndex++
          continue
        }
        if (!skillOnly && next.type === "assistant" && next.content_type === "tool_use") {
          if (next.tool_calls.length > 0) {
            mergedCalls.push(...next.tool_calls)
          }
          if (next.text && !merged.text) {
            merged.text = next.text
          }
          if (next.thinking) {
            merged.thinking = merged.thinking
              ? `${merged.thinking}\n\n${next.thinking}`
              : next.thinking
          }
          nextIndex++
          continue
        }
        break
      }

      output.push(finalizeMessage(merged))
      index = nextIndex - 1
      continue
    }

    const assembled: WorkingMessage = {
      ...message,
      tool_calls: [...message.tool_calls]
    }
    if (
      message.type === "assistant" &&
      message.content_type !== "tool_use" &&
      message.content_type !== "thinking"
    ) {
      let nextIndex = index + 1
      while (nextIndex < raw.length) {
        const next = raw[nextIndex]
        if (!next) break
        if (attachedThinking.has(next.uuid)) {
          nextIndex++
          continue
        }
        if (omitToolResultMessage(next)) {
          nextIndex++
          continue
        }
        if (next.type === "assistant" && next.content_type === "tool_use") {
          if (next.tool_calls.length > 0) {
            assembled.tool_calls.push(...next.tool_calls)
          }
          if (next.thinking) {
            assembled.thinking = assembled.thinking
              ? `${assembled.thinking}\n\n${next.thinking}`
              : next.thinking
          }
          nextIndex++
          continue
        }
        break
      }
      index = nextIndex - 1
    }

    output.push(finalizeMessage(assembled))
  }

  return output
}

export function assembleSessionDetail(rows: SessionRowsResult): AssembledSessionDetail {
  const sessionId = rows.session?.id ?? null
  const visibleMainMessages = rows.messages.filter((row) => {
    if (canonicalVisibility(row.visibility) !== "visible") return false
    if (sessionId === null) return true
    return row.agent_id === null || row.agent_id === sessionId
  })

  const sortedMessages = sortMessagesCanonically(visibleMainMessages)
  const workflows = assembleWorkflows(rows.workflows, rows.workflow_agents)
  const summaries = assembleSummaries(rows.summaries)
  const subagents = rows.subagents.map(toSubagentRef)
  const messages = assembleTimelineMessages(
    sortedMessages,
    rows.tool_calls,
    rows.tool_results,
    rows.subagents,
    workflows
  )

  return {
    session: rows.session,
    messages,
    subagents,
    workflows,
    summaries,
    total_visible_messages: Math.max(rows.total_visible_messages, visibleMainMessages.length),
    truncated: rows.truncated
  }
}

export function assembleSubagentDetail(rows: SubagentRowsResult): AssembledSubagentDetail {
  const visibleAgentMessages = rows.messages.filter(
    (row) => canonicalVisibility(row.visibility) === "visible" && row.agent_id === rows.agent_id
  )
  const sortedMessages = sortMessagesCanonically(visibleAgentMessages)
  const messages = assembleTimelineMessages(
    sortedMessages,
    rows.tool_calls,
    rows.tool_results,
    [],
    []
  )

  return {
    agent_id: rows.agent_id,
    messages
  }
}
