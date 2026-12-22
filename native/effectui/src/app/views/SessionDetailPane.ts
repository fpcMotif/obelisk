// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Command from "effect/ui/Command"
import type * as Component from "effect/ui/Component"
import * as UiSchema from "effect/ui/UiSchema"
import type * as View from "effect/ui/View"
import { ActionResultSchema } from "../schemas.js"
import {
  CopySnippet,
  GetSessionDetail,
  GetSubagentDetail,
  OpenFileRef,
  RevealPath
} from "../services.js"
import type {
  AssembledMessage,
  AssembledSummary,
  AssembledToolCall,
  AssembledWorkflow,
  DiffBlock,
  DiffLine
} from "../session-detail-types.js"
import {
  basenameOfPath,
  formatDurationMs,
  formatFailureMessage,
  formatTimestamp,
  formatTokenPair,
  sourceDotStyle,
  styles
} from "../styles.js"
import { type PortableElements, ui } from "../vocabulary.js"

export const DEFAULT_TIMELINE_MESSAGE_LIMIT = 200

export const NoticeToneSchema = Schema.Literals(["ok", "error", "info"])
export type NoticeTone = typeof NoticeToneSchema.Type

export const DetailStatusEvent = UiSchema.TaggedEnum({
  StatusNotice: {
    tone: NoticeToneSchema,
    text: Schema.String
  }
})
export type DetailStatusEvent = typeof DetailStatusEvent.Type

const DisclosureBucketSchema = Schema.Literals([
  "meta",
  "thinking",
  "skill",
  "input",
  "result",
  "subagent"
])
type DisclosureBucket = typeof DisclosureBucketSchema.Type

function toggleId(list: ReadonlyArray<string>, id: string, expanded: boolean): ReadonlyArray<string> {
  const has = list.includes(id)
  if (expanded && !has) return [...list, id]
  if (!expanded && has) return list.filter((entry) => entry !== id)
  return list
}

function firstDiffTargetLine(diff: DiffBlock | null): number | null {
  if (diff === null) return null
  for (const line of diff.lines) {
    if (line.kind === "add" && line.new_line !== null) return line.new_line
    if (line.kind === "del" && line.old_line !== null) return line.old_line
  }
  for (const line of diff.lines) {
    if (line.new_line !== null) return line.new_line
    if (line.old_line !== null) return line.old_line
  }
  return null
}

function roleLabelForMessage(msg: AssembledMessage): {
  readonly label: string
  readonly kind: "user" | "assistant" | "system"
} {
  if (msg.is_meta === 1) {
    return { label: "System", kind: "system" }
  }
  const normalized = (msg.role ?? msg.type).toLowerCase()
  if (normalized === "user" || normalized === "human") {
    return { label: "User", kind: "user" }
  }
  if (normalized === "assistant" || normalized === "agent" || normalized === "model") {
    return { label: "Assistant", kind: "assistant" }
  }
  if (normalized === "system") {
    return { label: "System", kind: "system" }
  }
  const fallback = (msg.role ?? msg.type).trim()
  return {
    label: fallback.length > 0 ? fallback : "Message",
    kind: "assistant"
  }
}

type PortableH<Msg> = View.WithTags<Msg, unknown, PortableElements>

function renderDiffLineRow<Msg>(h: PortableH<Msg>, line: DiffLine, index: number) {
  const rowStyle =
    line.kind === "add"
      ? styles.diffRowAdd
      : line.kind === "del"
        ? styles.diffRowDel
        : line.kind === "header"
          ? styles.diffRowHeader
          : styles.diffRowContext

  const prefix =
    line.kind === "add"
      ? "+"
      : line.kind === "del"
        ? "-"
        : line.kind === "header"
          ? "@@"
          : " "

  const prefixStyle =
    line.kind === "add"
      ? styles.diffPrefixAdd
      : line.kind === "del"
        ? styles.diffPrefixDel
        : styles.diffPrefixNeutral

  const codeStyle =
    line.kind === "add"
      ? styles.diffCodeAdd
      : line.kind === "del"
        ? styles.diffCodeDel
        : line.kind === "header"
          ? styles.diffCodeHeader
          : styles.diffCodeContext

  const oldLineText = line.old_line !== null ? String(line.old_line) : ""
  const newLineText = line.new_line !== null ? String(line.new_line) : ""

  return h.row.key(`diff-line-${index}`).prop("style", rowStyle).children(
    h.label
      .prop("value", oldLineText)
      .prop("fontDesign", "monospaced")
      .prop("style", styles.diffLineNumber),
    h.label
      .prop("value", newLineText)
      .prop("fontDesign", "monospaced")
      .prop("style", styles.diffLineNumber),
    h.label
      .prop("value", prefix)
      .prop("fontDesign", "monospaced")
      .prop("bold", line.kind === "add" || line.kind === "del")
      .prop("style", prefixStyle),
    h.label
      .prop("value", line.text)
      .prop("fontDesign", "monospaced")
      .prop("textSelectable", true)
      .prop("style", codeStyle)
  )
}

function renderDiffBlock<Msg>(h: PortableH<Msg>, diff: DiffBlock, toolCallId: string) {
  const kindLabel = diff.kind === "unified" ? "Unified patch" : "Structured diff"
  return h.stack
    .key(`diff-${toolCallId}`)
    .prop("accessibilityIdentifier", `tool-diff-${toolCallId}`)
    .prop("style", styles.diffContainer)
    .children(
      h.row.prop("style", styles.diffHeaderBar).children(
        h.label
          .prop("value", kindLabel)
          .prop("style", styles.captionText)
          .prop("bold", true),
        diff.file_path !== null &&
          h.label
            .prop("value", diff.file_path)
            .prop("fontDesign", "monospaced")
            .prop("textSelectable", true)
            .prop("truncationMode", "middle")
            .prop("lineLimit", 1)
            .prop("style", styles.monoCaption),
        h.spacer,
        h.label
          .prop("value", `+${diff.additions}`)
          .prop("fontDesign", "monospaced")
          .prop("style", styles.pillOk),
        h.label
          .prop("value", `-${diff.deletions}`)
          .prop("fontDesign", "monospaced")
          .prop("style", styles.pillError)
      ),
      diff.lines.map((line, idx) => h.lazy(renderDiffLineRow, line, idx))
    )
}

function renderWorkflowCard<Msg>(h: PortableH<Msg>, wf: AssembledWorkflow) {
  const title =
    wf.workflow_name !== null && wf.workflow_name.trim().length > 0
      ? wf.workflow_name.trim()
      : wf.run_id
  const statusText = wf.status ?? "recorded"
  const statusStyle =
    statusText === "completed" || statusText === "succeeded" || statusText === "ok"
      ? styles.pillOk
      : statusText === "failed" || statusText === "error"
        ? styles.pillError
        : styles.pillNeutral

  return h.stack
    .key(`wf-${wf.run_id}`)
    .prop("accessibilityIdentifier", `workflow-card-${wf.run_id}`)
    .prop("style", styles.workflowCard)
    .children(
      h.row.prop("style", styles.messageHeaderRow).children(
        h.label.prop("value", "Workflow").prop("style", styles.pillNeutral),
        h.label
          .prop("value", title)
          .prop("style", styles.cardTitle)
          .prop("textSelectable", true),
        h.label.prop("value", statusText).prop("style", statusStyle),
        h.spacer,
        h.label
          .prop("value", `${wf.agent_count} agents`)
          .prop("style", styles.pillNeutral),
        wf.duration_ms !== null &&
          h.label
            .prop("value", formatDurationMs(wf.duration_ms))
            .prop("style", styles.captionText),
        wf.total_tokens !== null &&
          h.label
            .prop("value", `${wf.total_tokens} tok`)
            .prop("style", styles.captionText)
      ),
      wf.agents.length > 0 &&
        h.stack.prop("style", { spacing: 4, alignment: "leading", maxWidth: "fill" }).children(
          wf.agents.map((agent) =>
            h.row
              .key(`wf-agent-${agent.agent_id}`)
              .prop("style", styles.workflowAgentRow)
              .children(
                agent.phase !== null &&
                  h.label
                    .prop("value", agent.phase)
                    .prop("style", styles.pillNeutral),
                h.label
                  .prop("value", agent.label ?? agent.agent_id)
                  .prop("fontDesign", "monospaced")
                  .prop("textSelectable", true)
                  .prop("style", styles.monoBody),
                agent.model !== null &&
                  h.label
                    .prop("value", agent.model)
                    .prop("style", styles.captionText),
                h.spacer,
                agent.state !== null &&
                  h.label
                    .prop("value", agent.state)
                    .prop("style", styles.pillNeutral),
                agent.tool_calls !== null &&
                  h.label
                    .prop("value", `${agent.tool_calls} tools`)
                    .prop("style", styles.captionText),
                agent.tokens !== null &&
                  h.label
                    .prop("value", `${agent.tokens} tok`)
                    .prop("style", styles.captionText),
                agent.duration_ms !== null &&
                  h.label
                    .prop("value", formatDurationMs(agent.duration_ms))
                    .prop("style", styles.captionText)
              )
          )
        )
    )
}

interface TimelineActionCallbacks<Msg, RSub = never> {
  readonly onToggleDisclosure: (bucket: DisclosureBucket, id: string, expanded: boolean) => Msg
  readonly onCopyText: (text: string) => Msg
  readonly onRevealFile: (path: string) => Msg
  readonly onOpenFile: (path: string, line: number | null) => Msg
  readonly renderSubagentInline?: (agentId: string) => View.Input<Msg, RSub>
}

interface ExpandedSets {
  readonly expandedMetaIds: ReadonlyArray<string>
  readonly expandedThinkingIds: ReadonlyArray<string>
  readonly expandedSkillIds: ReadonlyArray<string>
  readonly expandedInputIds: ReadonlyArray<string>
  readonly expandedResultIds: ReadonlyArray<string>
  readonly expandedSubagentIds: ReadonlyArray<string>
}

function renderToolCallEvidenceCard<Msg, RSub = never>(
  h: PortableH<Msg>,
  tc: AssembledToolCall,
  state: ExpandedSets,
  actions: TimelineActionCallbacks<Msg, RSub>
) {
  const targetFilePath =
    tc.file_path ?? tc.diff?.file_path ?? tc.result?.file_path ?? null
  const targetLine = firstDiffTargetLine(tc.diff)
  const isError = tc.result?.is_error === true
  const inputExpanded = state.expandedInputIds.includes(tc.id)
  const resultExpanded = state.expandedResultIds.includes(tc.id)
  const subagent = tc.subagent
  const subagentOpen =
    subagent !== null && state.expandedSubagentIds.includes(subagent.agent_id)

  return h.untitledGroupBox
    .key(`tc-${tc.id}`)
    .prop("accessibilityIdentifier", `tool-call-${tc.id}`)
    .prop("style", styles.evidenceBox)
    .children(
      h.stack.prop("style", styles.evidenceInner).children(
        h.row.prop("style", styles.messageHeaderRow).children(
          h.symbolImage
            .prop("systemName", tc.presentation === "skill" ? "sparkles" : "wrench.and.screwdriver")
            .prop("accessibilityLabel", tc.presentation === "skill" ? "Skill invocation" : "Tool call")
            .prop("style", styles.captionText),
          h.label
            .prop("value", tc.name)
            .prop("fontDesign", "monospaced")
            .prop("bold", true)
            .prop("textSelectable", true)
            .prop("style", styles.monoBody),
          tc.presentation === "skill" &&
            h.label
              .prop("value", "Skill")
              .prop("style", styles.pillSkill),
          isError &&
            h.label
              .prop("value", "Error")
              .prop("style", styles.pillError),
          tc.result !== null && !isError &&
            h.label
              .prop("value", "Completed")
              .prop("style", styles.pillOk),
          tc.input_summary !== null &&
            h.label
              .prop("value", tc.input_summary)
              .prop("lineLimit", 1)
              .prop("truncationMode", "tail")
              .prop("textSelectable", true)
              .prop("style", styles.mutedText),
          h.spacer
        ),

        targetFilePath !== null &&
          h.row.prop("style", styles.filterChipRow).children(
            h.symbolImage
              .prop("systemName", "doc.text")
              .prop("accessibilityLabel", "File path")
              .prop("style", styles.captionText),
            h.label
              .prop("value", targetFilePath)
              .prop("fontDesign", "monospaced")
              .prop("textSelectable", true)
              .prop("lineLimit", 1)
              .prop("truncationMode", "middle")
              .prop("style", styles.monoCaption),
            h.spacer,
            h.button
              .prop("accessibilityIdentifier", `tool-open-file-${tc.id}`)
              .prop("title", targetLine !== null ? `Open :${targetLine}` : "Open")
              .prop("buttonStyle", "bordered")
              .prop("controlSize", "small")
              .on("press", () => actions.onOpenFile(targetFilePath, targetLine)),
            h.button
              .prop("accessibilityIdentifier", `tool-reveal-file-${tc.id}`)
              .prop("title", "Reveal")
              .prop("buttonStyle", "bordered")
              .prop("controlSize", "small")
              .on("press", () => actions.onRevealFile(targetFilePath))
          ),

        tc.diff !== null && renderDiffBlock(h, tc.diff, tc.id),

        tc.input_json !== null && tc.input_json.trim().length > 0 &&
          h.disclosureGroup
            .prop("accessibilityIdentifier", `tool-input-disclosure-${tc.id}`)
            .prop("title", "Raw Input JSON")
            .prop("isExpanded", inputExpanded)
            .on("change", (expanded) =>
              actions.onToggleDisclosure("input", tc.id, expanded)
            )
            .children(
              h.stack.prop("style", styles.codeSurface).children(
                h.row.prop("style", styles.messageHeaderRow).children(
                  h.label
                    .prop("value", "Arguments payload")
                    .prop("style", styles.captionText),
                  h.spacer,
                  h.button
                    .prop("title", "Copy JSON")
                    .prop("buttonStyle", "borderless")
                    .prop("style", styles.quietButton)
                    .prop("controlSize", "small")
                    .on("press", () => actions.onCopyText(tc.input_json ?? ""))
                ),
                h.label
                  .prop("value", tc.input_json)
                  .prop("fontDesign", "monospaced")
                  .prop("textSelectable", true)
                  .prop("style", styles.monoCaption)
              )
            ),

        tc.result !== null &&
          tc.result.content !== null &&
          tc.result.content.trim().length > 0 &&
          h.disclosureGroup
            .prop("accessibilityIdentifier", `tool-result-disclosure-${tc.id}`)
            .prop("title", isError ? "Tool Error Output" : "Tool Result Output")
            .prop("isExpanded", resultExpanded)
            .on("change", (expanded) =>
              actions.onToggleDisclosure("result", tc.id, expanded)
            )
            .children(
              h.stack.prop("style", styles.codeSurface).children(
                h.row.prop("style", styles.messageHeaderRow).children(
                  h.label
                    .prop("value", isError ? "Error output" : "Result payload")
                    .prop("style", isError ? styles.errorText : styles.captionText),
                  h.spacer,
                  h.button
                    .prop("title", "Copy Output")
                    .prop("buttonStyle", "borderless")
                    .prop("style", styles.quietButton)
                    .prop("controlSize", "small")
                    .on("press", () => actions.onCopyText(tc.result?.content ?? ""))
                ),
                h.label
                  .prop("value", tc.result.content)
                  .prop("fontDesign", "monospaced")
                  .prop("textSelectable", true)
                  .prop("style", isError ? styles.errorText : styles.monoCaption)
              )
            ),

        subagent !== null &&
          h.stack
            .key(`subagent-card-${subagent.agent_id}`)
            .prop("accessibilityIdentifier", `subagent-card-${subagent.agent_id}`)
            .prop("style", styles.subagentCard)
            .children(
              h.row.prop("style", styles.messageHeaderRow).children(
                h.label.prop("value", "Subagent").prop("style", styles.pillNeutral),
                h.label
                  .prop("value", subagent.agent_type ?? subagent.agent_id)
                  .prop("fontDesign", "monospaced")
                  .prop("bold", true)
                  .prop("textSelectable", true)
                  .prop("style", styles.monoBody),
                subagent.duration_ms !== null &&
                  h.label
                    .prop("value", formatDurationMs(subagent.duration_ms))
                    .prop("style", styles.captionText),
                subagent.total_tokens !== null &&
                  h.label
                    .prop("value", `${subagent.total_tokens} tok`)
                    .prop("style", styles.captionText),
                h.spacer,
                actions.renderSubagentInline !== undefined &&
                  h.button
                    .prop("accessibilityIdentifier", `inspect-subagent-${subagent.agent_id}`)
                    .prop(
                      "title",
                      subagentOpen
                        ? "Hide Subagent Transcript"
                        : "Inspect Subagent Transcript"
                    )
                    .prop("buttonStyle", "bordered")
                    .prop("controlSize", "small")
                    .on("press", () =>
                      actions.onToggleDisclosure("subagent", subagent.agent_id, !subagentOpen)
                    )
              ),
              subagent.description !== null && subagent.description.trim().length > 0 &&
                h.label
                  .prop("value", subagent.description)
                  .prop("textSelectable", true)
                  .prop("style", styles.mutedText),
              subagentOpen &&
                actions.renderSubagentInline !== undefined &&
                actions.renderSubagentInline(subagent.agent_id)
            ),

        tc.workflow !== null && renderWorkflowCard(h, tc.workflow)
      )
    )
}

function renderCanonicalMessageCard<Msg, RSub = never>(
  h: PortableH<Msg>,
  msg: AssembledMessage,
  state: ExpandedSets,
  actions: TimelineActionCallbacks<Msg, RSub>
) {
  const roleInfo = roleLabelForMessage(msg)
  const roleBadgeStyle =
    roleInfo.kind === "user"
      ? styles.pillAccent
      : styles.pillNeutral

  const cardStyle =
    msg.is_meta === 1
      ? styles.messageCardMeta
      : roleInfo.kind === "user"
        ? styles.messageCardUser
        : styles.messageCardAssistant

  const tokenText = formatTokenPair(msg.input_tokens, msg.output_tokens)
  const metaExpanded = state.expandedMetaIds.includes(msg.uuid)
  const thinkingExpanded = state.expandedThinkingIds.includes(msg.uuid)
  const skillExpanded = state.expandedSkillIds.includes(msg.uuid)
  const messageText = msg.text !== null && msg.text.trim().length > 0 ? msg.text : null

  const headerRow = h.row.prop("style", styles.messageHeaderRow).children(
    h.label.prop("value", roleInfo.label).prop("style", roleBadgeStyle),
    msg.harness_kind !== null &&
      h.label
        .prop("value", `harness: ${msg.harness_kind}`)
        .prop("style", styles.pillNeutral),
    msg.skill !== null &&
      h.label
        .prop("value", `skill: ${msg.skill}`)
        .prop("style", styles.pillSkill),
    msg.model !== null &&
      h.label
        .prop("value", msg.model)
        .prop("fontDesign", "monospaced")
        .prop("style", styles.monoCaption),
    msg.turn_duration_ms !== null &&
      h.label
        .prop("value", formatDurationMs(msg.turn_duration_ms))
        .prop("style", styles.captionText),
    tokenText !== null &&
      h.label
        .prop("value", tokenText)
        .prop("style", styles.captionText),
    h.spacer,
    msg.timestamp !== null &&
      h.label
        .prop("value", formatTimestamp(msg.timestamp))
        .prop("style", styles.captionText),
    messageText !== null &&
      h.button
        .prop("accessibilityIdentifier", `copy-msg-${msg.uuid}`)
        .prop("title", "Copy")
        .prop("buttonStyle", "borderless")
        .prop("style", styles.quietButton)
        .prop("controlSize", "small")
        .on("press", () => actions.onCopyText(messageText))
  )

  if (msg.is_meta === 1) {
    return h.stack
      .key(`msg-${msg.uuid}`)
      .prop("accessibilityIdentifier", `message-meta-${msg.uuid}`)
      .prop("style", cardStyle)
      .children(
        headerRow,
        h.disclosureGroup
          .prop("accessibilityIdentifier", `meta-disclosure-${msg.uuid}`)
          .prop("title", "System / Harness Evidence")
          .prop("isExpanded", metaExpanded)
          .on("change", (expanded) =>
            actions.onToggleDisclosure("meta", msg.uuid, expanded)
          )
          .children(
            h.stack.prop("style", { spacing: 8, alignment: "leading", maxWidth: "fill", padding: { top: 6 } }).children(
              messageText !== null &&
                h.stack.prop("style", styles.codeSurface).children(
                  h.label
                    .prop("value", messageText)
                    .prop("fontDesign", "monospaced")
                    .prop("textSelectable", true)
                    .prop("style", styles.monoCaption)
                ),
              msg.tool_calls.map((tc) =>
                renderToolCallEvidenceCard(h, tc, state, actions)
              )
            )
          )
      )
  }

  return h.stack
    .key(`msg-${msg.uuid}`)
    .prop("accessibilityIdentifier", `message-card-${msg.uuid}`)
    .prop("style", cardStyle)
    .children(
      headerRow,

      msg.thinking !== null && msg.thinking.trim().length > 0 &&
        h.disclosureGroup
          .prop("accessibilityIdentifier", `thinking-disclosure-${msg.uuid}`)
          .prop("title", "Reasoning / Thinking")
          .prop("isExpanded", thinkingExpanded)
          .on("change", (expanded) =>
            actions.onToggleDisclosure("thinking", msg.uuid, expanded)
          )
          .children(
            h.stack.prop("style", styles.codeSurface).children(
              h.row.prop("style", styles.messageHeaderRow).children(
                h.label
                  .prop("value", "Recorded reasoning block")
                  .prop("style", styles.captionText),
                h.spacer,
                h.button
                  .prop("title", "Copy Thinking")
                  .prop("buttonStyle", "borderless")
                  .prop("style", styles.quietButton)
                  .prop("controlSize", "small")
                  .on("press", () => actions.onCopyText(msg.thinking ?? ""))
              ),
              h.label
                .prop("value", msg.thinking)
                .prop("textSelectable", true)
                .prop("style", styles.mutedText)
            )
          ),

      msg.skill_markdown !== null && msg.skill_markdown.trim().length > 0 &&
        h.disclosureGroup
          .prop("accessibilityIdentifier", `skill-disclosure-${msg.uuid}`)
          .prop("title", "Skill Instructions")
          .prop("isExpanded", skillExpanded)
          .on("change", (expanded) =>
            actions.onToggleDisclosure("skill", msg.uuid, expanded)
          )
          .children(
            h.stack.prop("style", styles.codeSurface).children(
              h.markdown
                .prop("source", msg.skill_markdown)
                .prop("style", styles.markdownBody)
            )
          ),

      messageText !== null &&
        h.markdown
          .prop("source", messageText)
          .prop("style", styles.markdownBody),

      msg.tool_calls.length > 0 &&
        h.stack
          .prop("style", { spacing: 8, alignment: "leading", maxWidth: "fill" })
          .children(
            msg.tool_calls.map((tc) =>
              renderToolCallEvidenceCard(h, tc, state, actions)
            )
          )
    )
}

export const SubagentTimelinePropsSchema = Schema.Struct({
  agentId: Schema.String,
  sessionId: Schema.NullOr(Schema.String)
})
export type SubagentTimelineProps = typeof SubagentTimelinePropsSchema.Type

const SubagentTimelineModelSchema = Schema.Struct({
  expandedMetaIds: Schema.Array(Schema.String),
  expandedThinkingIds: Schema.Array(Schema.String),
  expandedSkillIds: Schema.Array(Schema.String),
  expandedInputIds: Schema.Array(Schema.String),
  expandedResultIds: Schema.Array(Schema.String)
})

const SubagentTimelineMessage = UiSchema.TaggedEnum({
  ToggledDisclosure: {
    bucket: DisclosureBucketSchema,
    id: Schema.String,
    expanded: Schema.Boolean
  },
  RequestedCopy: { text: Schema.String },
  RequestedReveal: { path: Schema.String },
  RequestedOpenFile: { path: Schema.String, line: Schema.NullOr(Schema.Number) },
  CompletedFileAction: { label: Schema.String, result: ActionResultSchema }
})

const SubagentTimelineDef = ui({
  name: "SubagentTimeline",
  props: SubagentTimelinePropsSchema,
  model: SubagentTimelineModelSchema,
  message: SubagentTimelineMessage,
  events: DetailStatusEvent,
  queries: {
    subagent: {
      query: GetSubagentDetail,
      args: ({ props }) => ({ agentId: props.agentId })
    }
  }
})

export const SubagentTimeline = SubagentTimelineDef.make({
  init: () => ({
    expandedMetaIds: [],
    expandedThinkingIds: [],
    expandedSkillIds: [],
    expandedInputIds: [],
    expandedResultIds: []
  }),

  update: {
    ToggledDisclosure: ($, { bucket, id, expanded }) => {
      switch (bucket) {
        case "meta":
          return $.evolve({ expandedMetaIds: toggleId($.model.expandedMetaIds, id, expanded) })
        case "thinking":
          return $.evolve({ expandedThinkingIds: toggleId($.model.expandedThinkingIds, id, expanded) })
        case "skill":
          return $.evolve({ expandedSkillIds: toggleId($.model.expandedSkillIds, id, expanded) })
        case "input":
          return $.evolve({ expandedInputIds: toggleId($.model.expandedInputIds, id, expanded) })
        case "result":
          return $.evolve({ expandedResultIds: toggleId($.model.expandedResultIds, id, expanded) })
        case "subagent":
          return $.model
      }
    },

    RequestedCopy: ($, { text }) =>
      $.run(CopySnippet.make({ text }).pipe(Command.asNoop)),

    RequestedReveal: ($, { path }) =>
      $.run(
        RevealPath.make({ path, sessionId: $.props.sessionId }).pipe(
          Command.map((result) =>
            SubagentTimelineMessage.CompletedFileAction({ label: "Reveal path", result })
          )
        )
      ),

    RequestedOpenFile: ($, { path, line }) =>
      $.run(
        OpenFileRef.make({
          path,
          sessionId: $.props.sessionId,
          memoryId: null,
          line,
          column: null
        }).pipe(
          Command.map((result) =>
            SubagentTimelineMessage.CompletedFileAction({ label: "Open in editor", result })
          )
        )
      ),

    CompletedFileAction: ($, { label, result }) =>
      $.emit(
        DetailStatusEvent.StatusNotice({
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? (result.message ?? `${label} succeeded`)
            : `${label} failed: ${result.error ?? "Unknown error"}`
        })
      )
  },

  view: (h, model) =>
    AsyncResult.match(h.queries.subagent, {
      onInitial: () =>
        h.row.prop("style", styles.filterChipRow).children(
          h.progress
            .prop("title", `Loading subagent ${h.props.agentId}…`)
            .prop("progressViewStyle", "circular")
            .prop("controlSize", "small")
        ),

      onFailure: (failure) =>
        h.stack.prop("style", styles.codeSurface).children(
          h.label
            .prop("value", `Subagent query failed: ${formatFailureMessage(failure, (err) => err.message)}`)
            .prop("style", styles.errorText)
            .prop("textSelectable", true)
        ),

      onSuccess: ({ value: detail }) => {
        if (detail.messages.length === 0) {
          return h.label
            .prop("value", `No visible transcript rows recorded for subagent ${detail.agent_id}.`)
            .prop("style", styles.mutedText)
        }

        const expandedState: ExpandedSets = {
          expandedMetaIds: model.expandedMetaIds,
          expandedThinkingIds: model.expandedThinkingIds,
          expandedSkillIds: model.expandedSkillIds,
          expandedInputIds: model.expandedInputIds,
          expandedResultIds: model.expandedResultIds,
          expandedSubagentIds: []
        }

        const actions: TimelineActionCallbacks<typeof SubagentTimelineMessage.Type> = {
          onToggleDisclosure: (bucket, id, expanded) =>
            SubagentTimelineMessage.ToggledDisclosure({ bucket, id, expanded }),
          onCopyText: (text) => SubagentTimelineMessage.RequestedCopy({ text }),
          onRevealFile: (path) => SubagentTimelineMessage.RequestedReveal({ path }),
          onOpenFile: (path, line) => SubagentTimelineMessage.RequestedOpenFile({ path, line })
        }

        return h.stack
          .prop("accessibilityIdentifier", `subagent-timeline-${detail.agent_id}`)
          .prop("style", { spacing: 8, alignment: "leading", maxWidth: "fill", padding: { top: 6 } })
          .children(
            h.label
              .prop("value", `Subagent Transcript (${detail.messages.length} visible messages)`)
              .prop("style", styles.captionText)
              .prop("bold", true),
            detail.messages.map((msg) =>
              renderCanonicalMessageCard(h, msg, expandedState, actions)
            )
          )
      }
    })
})

export const SessionDetailPanePropsSchema = Schema.Struct({
  sessionId: Schema.NullOr(Schema.String)
})
export type SessionDetailPaneProps = typeof SessionDetailPanePropsSchema.Type

export const SessionDetailPaneModelSchema = Schema.Struct({
  showAllMessages: Schema.Boolean,
  summariesExpanded: Schema.Boolean,
  expandedMetaIds: Schema.Array(Schema.String),
  expandedThinkingIds: Schema.Array(Schema.String),
  expandedSkillIds: Schema.Array(Schema.String),
  expandedInputIds: Schema.Array(Schema.String),
  expandedResultIds: Schema.Array(Schema.String),
  expandedSubagentIds: Schema.Array(Schema.String)
})
export type SessionDetailPaneModel = typeof SessionDetailPaneModelSchema.Type

export const SessionDetailPaneMessage = UiSchema.TaggedEnum({
  ResetForSession: {},
  LoadedAllMessages: {},
  ToggledSummaries: { expanded: Schema.Boolean },
  ToggledDisclosure: {
    bucket: DisclosureBucketSchema,
    id: Schema.String,
    expanded: Schema.Boolean
  },
  RequestedCopy: { text: Schema.String },
  RequestedReveal: { path: Schema.String, label: Schema.String },
  RequestedOpenFile: { path: Schema.String, line: Schema.NullOr(Schema.Number) },
  CompletedAction: { label: Schema.String, result: ActionResultSchema },
  ForwardedNotice: { tone: NoticeToneSchema, text: Schema.String }
})
export type SessionDetailPaneMessage = typeof SessionDetailPaneMessage.Type

const SessionDetailPaneDef = ui({
  name: "SessionDetailPane",
  props: SessionDetailPanePropsSchema,
  model: SessionDetailPaneModelSchema,
  message: SessionDetailPaneMessage,
  events: DetailStatusEvent,
  queries: {
    detail: {
      query: GetSessionDetail,
      args: ({ model, props }) =>
        props.sessionId === null
          ? undefined
          : {
              sessionId: props.sessionId,
              limit: model.showAllMessages ? null : DEFAULT_TIMELINE_MESSAGE_LIMIT
            }
    }
  }
})

const renderSummaryItem = SessionDetailPaneDef.fragment((h, summary: AssembledSummary) => {
  const tokens = formatTokenPair(summary.input_tokens, summary.output_tokens)
  return h.stack
    .key(`summary-${summary.id}`)
    .prop("style", styles.summaryInner)
    .children(
      h.row.prop("style", styles.messageHeaderRow).children(
        h.label
          .prop("value", "Recorded Session Summary")
          .prop("style", styles.captionText)
          .prop("bold", true),
        summary.timestamp !== null &&
          h.label
            .prop("value", formatTimestamp(summary.timestamp))
            .prop("style", styles.captionText),
        tokens !== null &&
          h.label
            .prop("value", tokens)
            .prop("style", styles.captionText)
      ),
      summary.content !== null && summary.content.trim().length > 0 &&
        h.markdown
          .prop("source", summary.content)
          .prop("style", styles.markdownBody)
    )
})

const initialDetailModel = (): SessionDetailPaneModel => ({
  showAllMessages: false,
  summariesExpanded: false,
  expandedMetaIds: [],
  expandedThinkingIds: [],
  expandedSkillIds: [],
  expandedInputIds: [],
  expandedResultIds: [],
  expandedSubagentIds: []
})

export const SessionDetailPane = SessionDetailPaneDef.make({
  init: initialDetailModel,

  onPropsChange: (next, prev) =>
    next.sessionId !== prev.sessionId
      ? SessionDetailPaneMessage.ResetForSession()
      : undefined,

  update: {
    ResetForSession: () => initialDetailModel(),

    LoadedAllMessages: ($) => $.evolve({ showAllMessages: true }),

    ToggledSummaries: ($, { expanded }) =>
      $.evolve({ summariesExpanded: expanded }),

    ToggledDisclosure: ($, { bucket, id, expanded }) => {
      switch (bucket) {
        case "meta":
          return $.evolve({ expandedMetaIds: toggleId($.model.expandedMetaIds, id, expanded) })
        case "thinking":
          return $.evolve({ expandedThinkingIds: toggleId($.model.expandedThinkingIds, id, expanded) })
        case "skill":
          return $.evolve({ expandedSkillIds: toggleId($.model.expandedSkillIds, id, expanded) })
        case "input":
          return $.evolve({ expandedInputIds: toggleId($.model.expandedInputIds, id, expanded) })
        case "result":
          return $.evolve({ expandedResultIds: toggleId($.model.expandedResultIds, id, expanded) })
        case "subagent":
          return $.evolve({ expandedSubagentIds: toggleId($.model.expandedSubagentIds, id, expanded) })
      }
    },

    RequestedCopy: ($, { text }) =>
      $.run(CopySnippet.make({ text }).pipe(Command.asNoop)),

    RequestedReveal: ($, { path, label }) =>
      $.run(
        RevealPath.make({
          path,
          sessionId: $.props.sessionId
        }).pipe(
          Command.map((result) =>
            SessionDetailPaneMessage.CompletedAction({ label, result })
          )
        )
      ),

    RequestedOpenFile: ($, { path, line }) =>
      $.run(
        OpenFileRef.make({
          path,
          sessionId: $.props.sessionId,
          memoryId: null,
          line,
          column: null
        }).pipe(
          Command.map((result) =>
            SessionDetailPaneMessage.CompletedAction({ label: "Open in editor", result })
          )
        )
      ),

    CompletedAction: ($, { label, result }) =>
      $.emit(
        DetailStatusEvent.StatusNotice({
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? (result.message ?? `${label} succeeded`)
            : `${label} failed: ${result.error ?? "Unknown error"}`
        })
      ),

    ForwardedNotice: ($, { tone, text }) =>
      $.emit(DetailStatusEvent.StatusNotice({ tone, text }))
  },

  view: (h, model) => {
    const activeSessionId = h.props.sessionId
    if (activeSessionId === null) {
      return h.stack
        .prop("accessibilityIdentifier", "session-detail-empty")
        .prop("style", styles.detailPane)
        .children(
          h.stack.prop("style", styles.emptyState).children(
            h.symbolImage
              .prop("systemName", "text.magnifyingglass")
              .prop("accessibilityLabel", "No session selected")
              .prop("style", styles.paneTitle),
            h.label
              .prop("value", "Select a session to audit")
              .prop("style", styles.cardTitle),
            h.label
              .prop(
                "value",
                "Inspect the ADR-0007 canonical timeline, tool inputs and outputs, structured diffs, subagents, and local transcript provenance."
              )
              .prop("style", styles.mutedText)
              .prop("multilineTextAlignment", "center")
          )
        )
    }

    const content = AsyncResult.match(h.queries.detail, {
      onInitial: () =>
        h.stack.prop("style", styles.emptyState).children(
          h.progress
            .prop("title", "Assembling canonical session timeline…")
            .prop("progressViewStyle", "circular")
        ),

      onFailure: (failure) =>
        h.stack.prop("style", styles.emptyState).children(
          h.symbolImage
            .prop("systemName", "exclamationmark.octagon.fill")
            .prop("accessibilityLabel", "Session load failed")
            .prop("style", styles.errorText),
          h.label
            .prop("value", "Failed to load session detail")
            .prop("style", styles.cardTitle),
          h.label
            .prop("value", formatFailureMessage(failure, (err) => err.message))
            .prop("style", styles.mutedText)
            .prop("textSelectable", true)
        ),

      onSuccess: ({ value: detail, waiting }) => {
        const session = detail.session
        const title =
          session?.title !== null &&
          session?.title !== undefined &&
          session.title.trim().length > 0
            ? session.title.trim()
            : `(Session ${activeSessionId})`
        const sourceBadge = session?.source ?? "unknown"
        const projectLabel =
          session?.project !== null && session?.project !== undefined && session.project.trim().length > 0
            ? basenameOfPath(session.project)
            : null
        const timeSpan = `${formatTimestamp(session?.started_at ?? null)} → ${formatTimestamp(session?.ended_at ?? null)}`
        const countLabel = detail.truncated
          ? `Showing ${detail.messages.length} of ${detail.total_visible_messages} visible messages (bounded)`
          : `${detail.messages.length} visible messages`

        const provenanceHeader = h.stack
          .prop("accessibilityIdentifier", "session-provenance-header")
          .prop("style", styles.provenanceHeader)
          .children(
            h.row.prop("style", styles.messageHeaderRow).children(
              h.label
                .prop("value", title)
                .prop("accessibilityHeading", true)
                .prop("textSelectable", true)
                .prop("lineLimit", 2)
                .prop("style", styles.paneTitle),
              h.spacer,
              waiting &&
                h.label
                  .prop("value", "Refreshing…")
                  .prop("style", styles.captionText),
              h.row.prop("style", styles.sourceTag).children(
                h.stack.prop("style", sourceDotStyle(sourceBadge)),
                h.label
                  .prop("value", sourceBadge)
                  .prop("style", styles.captionText)
              )
            ),

            h.row.prop("style", styles.filterChipRow).children(
              projectLabel !== null &&
                h.symbolLabel
                  .prop("title", projectLabel)
                  .prop("systemImage", "folder")
                  .prop("style", styles.captionText),
              session?.git_branch !== null &&
                session?.git_branch !== undefined &&
                session.git_branch.trim().length > 0 &&
                h.symbolLabel
                  .prop("title", session.git_branch)
                  .prop("systemImage", "arrow.triangle.branch")
                  .prop("style", styles.monoCaption),
              h.label
                .prop("value", timeSpan)
                .prop("style", styles.captionText),
              h.spacer,
              h.label
                .prop("value", countLabel)
                .prop("style", detail.truncated ? styles.pillWarn : styles.pillNeutral)
            ),

            h.row.prop("style", styles.filterChipRow).children(
              h.label
                .prop("value", `ID: ${activeSessionId}`)
                .prop("fontDesign", "monospaced")
                .prop("textSelectable", true)
                .prop("lineLimit", 1)
                .prop("truncationMode", "middle")
                .prop("style", styles.monoCaption),
              h.button
                .prop("title", "Copy ID")
                .prop("buttonStyle", "borderless")
                .prop("style", styles.quietButton)
                .prop("controlSize", "small")
                .on("press", SessionDetailPaneMessage.RequestedCopy({ text: activeSessionId })),
              h.spacer,
              detail.truncated && !model.showAllMessages &&
                h.button
                  .prop("accessibilityIdentifier", "load-all-messages")
                  .prop("title", `Load all ${detail.total_visible_messages} messages`)
                  .prop("buttonStyle", "borderedProminent")
                  .prop("style", styles.accentButton)
                  .prop("controlSize", "small")
                  .on("press", SessionDetailPaneMessage.LoadedAllMessages()),
              session?.jsonl_path !== null &&
                session?.jsonl_path !== undefined &&
                h.button
                  .prop("accessibilityIdentifier", "reveal-transcript-btn")
                  .prop("title", "Reveal Transcript")
                  .prop("buttonStyle", "bordered")
                  .prop("controlSize", "small")
                  .on("press", () =>
                    SessionDetailPaneMessage.RequestedReveal({
                      path: session.jsonl_path ?? "",
                      label: "Reveal transcript"
                    })
                  ),
              session?.project_path !== null &&
                session?.project_path !== undefined &&
                h.button
                  .prop("accessibilityIdentifier", "reveal-project-btn")
                  .prop("title", "Reveal Project")
                  .prop("buttonStyle", "bordered")
                  .prop("controlSize", "small")
                  .on("press", () =>
                    SessionDetailPaneMessage.RequestedReveal({
                      path: session.project_path ?? "",
                      label: "Reveal project"
                    })
                  )
            )
          )

        const summariesSection =
          detail.summaries.length > 0
            ? h.disclosureGroup
                .prop("accessibilityIdentifier", "session-summaries-disclosure")
                .prop("title", `Session Summaries (${detail.summaries.length})`)
                .prop("isExpanded", model.summariesExpanded)
                .prop("style", styles.summaryBox)
                .on("change", (expanded) =>
                  SessionDetailPaneMessage.ToggledSummaries({ expanded })
                )
                .children(
                  h.stack
                    .prop("style", { spacing: 8, alignment: "leading", maxWidth: "fill", padding: { top: 6 } })
                    .children(
                      detail.summaries.map((summary) => h.lazy(renderSummaryItem, summary))
                    )
                )
            : null

        const expandedState: ExpandedSets = {
          expandedMetaIds: model.expandedMetaIds,
          expandedThinkingIds: model.expandedThinkingIds,
          expandedSkillIds: model.expandedSkillIds,
          expandedInputIds: model.expandedInputIds,
          expandedResultIds: model.expandedResultIds,
          expandedSubagentIds: model.expandedSubagentIds
        }

        const actions: TimelineActionCallbacks<
          typeof SessionDetailPaneMessage.Type,
          Component.Requirements<typeof SubagentTimeline>
        > = {
          onToggleDisclosure: (bucket, id, expanded) =>
            SessionDetailPaneMessage.ToggledDisclosure({ bucket, id, expanded }),
          onCopyText: (text) => SessionDetailPaneMessage.RequestedCopy({ text }),
          onRevealFile: (path) =>
            SessionDetailPaneMessage.RequestedReveal({
              path,
              label: "Reveal file"
            }),
          onOpenFile: (path, line) =>
            SessionDetailPaneMessage.RequestedOpenFile({ path, line }),
          renderSubagentInline: (agentId) =>
            SubagentTimeline(h, {
              key: `subagent-${agentId}`,
              props: {
                agentId,
                sessionId: activeSessionId
              },
              onEmit: (ev) =>
                SessionDetailPaneMessage.ForwardedNotice({
                  tone: ev.tone,
                  text: ev.text
                })
            })
        }

        const timelineBody =
          detail.messages.length === 0
            ? h.stack.prop("style", styles.emptyState).children(
                h.label
                  .prop("value", "No visible timeline messages in this session.")
                  .prop("style", styles.mutedText)
              )
            : h.list
                .prop("accessibilityIdentifier", "session-timeline-list")
                .prop("style", styles.fullList)
                .children(
                  detail.messages.map((msg) =>
                    renderCanonicalMessageCard(h, msg, expandedState, actions)
                  )
                )

        return h.stack.prop("style", styles.appShell).children(
          provenanceHeader,
          h.divider,
          summariesSection !== null && summariesSection,
          summariesSection !== null && h.divider,
          timelineBody
        )
      }
    })

    return h.stack
      .prop("accessibilityIdentifier", "session-detail-pane")
      .prop("style", styles.detailPane)
      .children(content)
  }
})
