// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Command from "effect/ui/Command"
import * as UiSchema from "effect/ui/UiSchema"
import {
  ActionResultSchema,
  type MemoryBodySource,
  type MemoryRecord
} from "../schemas.js"
import {
  CopySnippet,
  GetMemories,
  GetMemoryBody,
  OpenFileRef,
  RevealPath
} from "../services.js"
import {
  basenameOfPath,
  buildRowIdTable,
  formatFailureMessage,
  formatTimestamp,
  resolveListSelection,
  styles
} from "../styles.js"
import { ui } from "../vocabulary.js"
import { NoticeToneSchema } from "./SessionDetailPane.js"

export const DEFAULT_MEMORIES_LIMIT = 200

export const MemoriesPaneModelSchema = Schema.Struct({
  searchQuery: Schema.String,
  includeArchived: Schema.Boolean,
  selectedMemoryId: Schema.NullOr(Schema.String),
  limit: Schema.Number
})
export type MemoriesPaneModel = typeof MemoriesPaneModelSchema.Type

export const MemoriesPaneEvent = UiSchema.TaggedEnum({
  JumpToSession: { sessionId: Schema.String },
  StatusNotice: { tone: NoticeToneSchema, text: Schema.String }
})
export type MemoriesPaneEvent = typeof MemoriesPaneEvent.Type

export const MemoriesPaneMessage = UiSchema.TaggedEnum({
  ChangedSearch: { query: Schema.String },
  SubmittedSearch: { query: Schema.String },
  ClearedSearch: {},
  ToggledIncludeArchived: { includeArchived: Schema.Boolean },
  SelectedRow: { rowId: Schema.NullOr(Schema.String) },
  PressedJumpToSession: { sessionId: Schema.String },
  RequestedCopy: { text: Schema.String },
  RequestedRevealFile: { path: Schema.String, sessionId: Schema.NullOr(Schema.String) },
  RequestedOpenEditor: {
    path: Schema.String,
    sessionId: Schema.NullOr(Schema.String),
    memoryId: Schema.String
  },
  CompletedAction: { label: Schema.String, result: ActionResultSchema }
})
export type MemoriesPaneMessage = typeof MemoriesPaneMessage.Type

function pickActiveMemory(
  memories: ReadonlyArray<MemoryRecord>,
  selectedId: string | null
): MemoryRecord | null {
  if (memories.length === 0) return null
  if (selectedId !== null) {
    const exact = memories.find((m) => m.id === selectedId)
    if (exact !== undefined) return exact
  }
  return memories[0] ?? null
}

function memoryDisplayTitle(memory: MemoryRecord): string {
  if (memory.summary !== null && memory.summary.trim().length > 0) {
    return memory.summary.trim()
  }
  if (memory.path !== null && memory.path.trim().length > 0) {
    return basenameOfPath(memory.path)
  }
  return memory.id
}

const MemoriesPaneDef = ui({
  name: "MemoriesPane",
  model: MemoriesPaneModelSchema,
  message: MemoriesPaneMessage,
  events: MemoriesPaneEvent,
  queries: {
    memories: {
      query: GetMemories,
      args: ({ model }) => ({
        query: model.searchQuery.trim(),
        includeArchived: model.includeArchived,
        limit: model.limit
      })
    },
    memoryBody: {
      query: GetMemoryBody,
      args: ({ model, queries }) => {
        if (queries.memories._tag !== "Success") return undefined
        const active = pickActiveMemory(
          queries.memories.value.memories,
          model.selectedMemoryId
        )
        if (active === null || active.body !== null) return undefined
        return { id: active.id }
      }
    }
  }
})

const renderMemoryCard = MemoriesPaneDef.fragment(
  (h, memory: MemoryRecord, selected: boolean, rowId: string) => {
    const title = memoryDisplayTitle(memory)
    const archived = memory.deleted_at !== null
    const timestamp = formatTimestamp(memory.updated_at ?? memory.created_at)

    return h.stack
      .key(rowId)
      .prop("accessibilityIdentifier", `memory-row-${rowId}`)
      .prop("style", selected ? styles.memoryCardSelected : styles.memoryCard)
      .children(
        h.row.prop("style", styles.messageHeaderRow).children(
          h.label
            .prop("value", title)
            .prop("style", styles.cardTitle)
            .prop("lineLimit", 2),
          h.spacer,
          h.label
            .prop("value", archived ? "Archived" : "Active")
            .prop("style", archived ? styles.pillWarn : styles.pillOk)
        ),
        h.row.prop("style", styles.filterChipRow).children(
          memory.project !== null &&
            memory.project.trim().length > 0 &&
            h.label
              .prop("value", basenameOfPath(memory.project))
              .prop("style", styles.pillNeutral),
          h.label
            .prop("value", timestamp)
            .prop("style", styles.captionText),
          h.spacer,
          memory.body !== null &&
            h.label
              .prop("value", "inline")
              .prop("style", styles.pillNeutral)
        )
      )
  }
)

function provenanceBadgeStyle(source: MemoryBodySource) {
  switch (source) {
    case "inline":
      return styles.pillOk
    case "file":
      return styles.pillNeutral
    case "missing":
      return styles.pillWarn
  }
}

export const MemoriesPane = MemoriesPaneDef.make({
  init: () => ({
    searchQuery: "",
    includeArchived: false,
    selectedMemoryId: null,
    limit: DEFAULT_MEMORIES_LIMIT
  }),

  update: {
    ChangedSearch: ($, { query }) => $.evolve({ searchQuery: query }),

    SubmittedSearch: ($, { query }) => $.evolve({ searchQuery: query }),

    ClearedSearch: ($) => $.evolve({ searchQuery: "" }),

    ToggledIncludeArchived: ($, { includeArchived }) =>
      $.evolve({ includeArchived }),

    SelectedRow: ($, { rowId }) => {
      if (rowId === null) {
        return $.evolve({ selectedMemoryId: null })
      }
      if ($.queries.memories._tag === "Success") {
        const table = buildRowIdTable(
          $.queries.memories.value.memories.map((m) => m.id),
          "memory"
        )
        const original = table.toOriginalId.get(rowId) ?? rowId
        return $.evolve({ selectedMemoryId: original })
      }
      return $.evolve({ selectedMemoryId: rowId })
    },

    PressedJumpToSession: ($, { sessionId }) =>
      $.emit(MemoriesPaneEvent.JumpToSession({ sessionId })),

    RequestedCopy: ($, { text }) =>
      $.run(CopySnippet.make({ text }).pipe(Command.asNoop)),

    RequestedRevealFile: ($, { path, sessionId }) =>
      $.run(
        RevealPath.make({ path, sessionId }).pipe(
          Command.map((result) =>
            MemoriesPaneMessage.CompletedAction({ label: "Reveal memory file", result })
          )
        )
      ),

    RequestedOpenEditor: ($, { path, sessionId, memoryId }) =>
      $.run(
        OpenFileRef.make({
          path,
          sessionId,
          memoryId,
          line: null,
          column: null
        }).pipe(
          Command.map((result) =>
            MemoriesPaneMessage.CompletedAction({ label: "Open memory in editor", result })
          )
        )
      ),

    CompletedAction: ($, { label, result }) =>
      $.emit(
        MemoriesPaneEvent.StatusNotice({
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? (result.message ?? `${label} succeeded`)
            : `${label} failed: ${result.error ?? "Unknown error"}`
        })
      )
  },

  view: (h, model) => {
    const memoriesSuccess =
      h.queries.memories._tag === "Success" ? h.queries.memories.value : null
    const activeCount = memoriesSuccess?.active_count ?? 0
    const archivedCount = memoriesSuccess?.archived_count ?? 0

    const leftToolbar = h.stack.prop("style", styles.filterToolbar).children(
      h.row.prop("style", styles.searchBox).children(
        h.symbolImage
          .prop("systemName", "magnifyingglass")
          .prop("accessibilityLabel", "Search memories icon")
          .prop("style", styles.captionText),
        h.textField
          .prop("accessibilityIdentifier", "memories-search-field")
          .prop("accessibilityLabel", "Search memories")
          .prop("placeholder", "Search memories (FTS5 & path)…")
          .prop("value", model.searchQuery)
          .prop("submitLabel", "search")
          .prop("textFieldStyle", "plain")
          .prop("style", styles.searchInput)
          .on("change", (query) => MemoriesPaneMessage.ChangedSearch({ query }))
          .on("submit", (query) => MemoriesPaneMessage.SubmittedSearch({ query })),
        model.searchQuery.length > 0 &&
          h.button
            .prop("accessibilityIdentifier", "memories-search-clear")
            .prop("title", "Clear")
            .prop("buttonStyle", "borderless")
            .prop("style", styles.quietButton)
            .prop("controlSize", "small")
            .on("press", MemoriesPaneMessage.ClearedSearch())
      ),
      h.checkbox
        .prop("accessibilityIdentifier", "memories-include-archived")
        .prop("style", styles.accentButton)
        .prop("title", `Include archived (${activeCount} active / ${archivedCount} archived)`)
        .prop("checked", model.includeArchived)
        .prop("controlSize", "small")
        .on("change", (includeArchived) =>
          MemoriesPaneMessage.ToggledIncludeArchived({ includeArchived })
        )
    )

    const leftListBody = AsyncResult.match(h.queries.memories, {
      onInitial: () =>
        h.stack.prop("style", styles.emptyState).children(
          h.progress
            .prop("title", "Loading memories…")
            .prop("progressViewStyle", "circular")
        ),

      onFailure: (failure) =>
        h.stack.prop("style", styles.emptyState).children(
          h.symbolImage
            .prop("systemName", "exclamationmark.triangle.fill")
            .prop("accessibilityLabel", "Memories query error")
            .prop("style", styles.errorText),
          h.label
            .prop("value", "Failed to load memories")
            .prop("style", styles.cardTitle),
          h.label
            .prop("value", formatFailureMessage(failure, (err) => err.message))
            .prop("style", styles.mutedText)
            .prop("textSelectable", true)
        ),

      onSuccess: ({ value: result }) => {
        if (result.memories.length === 0) {
          return h.stack
            .prop("accessibilityIdentifier", "memories-empty-state")
            .prop("style", styles.emptyState)
            .children(
              h.symbolImage
                .prop("systemName", "brain.head.profile")
                .prop("accessibilityLabel", "No memories")
                .prop("style", styles.paneTitle),
              h.label
                .prop(
                  "value",
                  model.searchQuery.trim().length > 0
                    ? "No matching memories"
                    : "No durable memories recorded"
                )
                .prop("style", styles.cardTitle),
              h.label
                .prop(
                  "value",
                  model.includeArchived
                    ? "No active or archived memory records match your current query."
                    : "Toggle 'Include archived' to inspect revoked tombstones, or create memories via Obelisk."
                )
                .prop("style", styles.mutedText)
                .prop("multilineTextAlignment", "center")
            )
        }

        const active = pickActiveMemory(result.memories, model.selectedMemoryId)
        const rowTable = buildRowIdTable(
          result.memories.map((m) => m.id),
          "memory"
        )
        const currentSelection = resolveListSelection(
          active?.id ?? null,
          rowTable.toRowId
        )

        return h.list
          .prop("accessibilityIdentifier", "memories-list")
          .prop("style", styles.fullList)
          .prop("rowIDs", rowTable.rowIds)
          .prop("selection", currentSelection)
          .on("select", (rowId) => MemoriesPaneMessage.SelectedRow({ rowId }))
          .children(
            result.memories.map((memory, idx) => {
              const rowId = rowTable.rowIds[idx] ?? `memory-${idx}`
              return h.lazy(
                renderMemoryCard,
                memory,
                active?.id === memory.id,
                rowId
              )
            })
          )
      }
    })

    const selectedMemory =
      memoriesSuccess !== null
        ? pickActiveMemory(memoriesSuccess.memories, model.selectedMemoryId)
        : null

    const contractRow = (key: string, value: string, monospace = false) =>
      h.row.prop("style", styles.contractFieldRow).children(
        h.label
          .prop("value", key)
          .prop("style", styles.contractKeyLabel),
        h.label
          .prop("value", value)
          .prop("fontDesign", monospace ? "monospaced" : "default")
          .prop("textSelectable", true)
          .prop("style", styles.contractValueLabel)
      )

    const rightDetailBody =
      selectedMemory === null
        ? h.stack
            .prop("accessibilityIdentifier", "memory-detail-empty")
            .prop("style", styles.emptyState)
            .children(
              h.symbolImage
                .prop("systemName", "doc.text.magnifyingglass")
                .prop("accessibilityLabel", "Select a memory")
                .prop("style", styles.paneTitle),
              h.label
                .prop("value", "No memory selected")
                .prop("style", styles.cardTitle),
              h.label
                .prop(
                  "value",
                  "Select a memory record to inspect its Stage 1 sync contract fields, tombstone provenance, and markdown body."
                )
                .prop("style", styles.mutedText)
                .prop("multilineTextAlignment", "center")
            )
        : (() => {
            const isArchived = selectedMemory.deleted_at !== null
            const messageRange =
              selectedMemory.message_start !== null || selectedMemory.message_end !== null
                ? `${selectedMemory.message_start ?? "start"} .. ${selectedMemory.message_end ?? "end"}`
                : "—"

            const bodySection =
              selectedMemory.body !== null
                ? h.stack.prop("style", styles.contractGridCard).children(
                    h.row.prop("style", styles.messageHeaderRow).children(
                      h.label
                        .prop("value", "Markdown Body")
                        .prop("style", styles.cardTitle),
                      h.label
                        .prop("value", "resolved_from: inline")
                        .prop("style", provenanceBadgeStyle("inline")),
                      h.spacer,
                      h.button
                        .prop("title", "Copy Markdown")
                        .prop("buttonStyle", "bordered")
                        .prop("controlSize", "small")
                        .on("press", () =>
                          MemoriesPaneMessage.RequestedCopy({
                            text: selectedMemory.body ?? ""
                          })
                        )
                    ),
                    h.divider,
                    h.markdown
                      .prop("source", selectedMemory.body)
                      .prop("style", styles.markdownBody)
                  )
                : AsyncResult.match(h.queries.memoryBody, {
                    onInitial: () =>
                      h.stack.prop("style", styles.contractGridCard).children(
                        h.progress
                          .prop("title", "Reading memory markdown body…")
                          .prop("progressViewStyle", "linear")
                      ),

                    onFailure: (failure) =>
                      h.stack.prop("style", styles.contractGridCard).children(
                        h.label
                          .prop(
                            "value",
                            `Failed to resolve memory body: ${formatFailureMessage(failure, (err) => err.message)}`
                          )
                          .prop("style", styles.errorText)
                          .prop("textSelectable", true)
                      ),

                    onSuccess: ({ value: bodyResult }) =>
                      h.stack.prop("style", styles.contractGridCard).children(
                        h.row.prop("style", styles.messageHeaderRow).children(
                          h.label
                            .prop("value", "Markdown Body")
                            .prop("style", styles.cardTitle),
                          h.label
                            .prop("value", `resolved_from: ${bodyResult.resolved_from}`)
                            .prop("style", provenanceBadgeStyle(bodyResult.resolved_from)),
                          h.spacer,
                          bodyResult.body !== null &&
                            bodyResult.body.length > 0 &&
                            h.button
                              .prop("title", "Copy Markdown")
                              .prop("buttonStyle", "bordered")
                              .prop("controlSize", "small")
                              .on("press", () =>
                                MemoriesPaneMessage.RequestedCopy({
                                  text: bodyResult.body ?? ""
                                })
                              )
                        ),
                        h.divider,
                        bodyResult.body !== null && bodyResult.body.trim().length > 0
                          ? h.markdown
                              .prop("source", bodyResult.body)
                              .prop("style", styles.markdownBody)
                          : h.label
                              .prop(
                                "value",
                                bodyResult.resolved_from === "missing"
                                  ? "Memory markdown file is unavailable or outside validated project roots."
                                  : "(Empty memory body)"
                              )
                              .prop("style", styles.mutedText)
                      )
                  })

            return h.scroll
              .prop("accessibilityIdentifier", "memory-detail-scroll")
              .prop("style", styles.fullScroll)
              .children(
                h.stack.prop("style", styles.memoryDetailContent).children(
                  h.row.prop("style", styles.messageHeaderRow).children(
                    h.label
                      .prop("value", memoryDisplayTitle(selectedMemory))
                      .prop("accessibilityHeading", true)
                      .prop("textSelectable", true)
                      .prop("style", styles.paneTitle),
                    h.spacer,
                    h.label
                      .prop(
                        "value",
                        isArchived ? "Archived (Tombstone)" : "Active"
                      )
                      .prop("style", isArchived ? styles.pillWarn : styles.pillOk)
                  ),

                  h.stack
                    .prop("accessibilityIdentifier", "memory-sync-contract-card")
                    .prop("style", styles.contractGridCard)
                    .children(
                      h.row.prop("style", styles.messageHeaderRow).children(
                        h.label
                          .prop("value", "Stage 1 Sync-Ready Memory Contract")
                          .prop("style", styles.cardTitle),
                        h.spacer,
                        h.button
                          .prop("accessibilityIdentifier", "memory-copy-id")
                          .prop("title", "Copy ID")
                          .prop("buttonStyle", "bordered")
                          .prop("controlSize", "small")
                          .on("press", () =>
                            MemoriesPaneMessage.RequestedCopy({
                              text: selectedMemory.id
                            })
                          )
                      ),
                      h.divider,
                      contractRow("id", selectedMemory.id, true),
                      contractRow(
                        "updated_at",
                        selectedMemory.updated_at !== null
                          ? `${selectedMemory.updated_at} (${formatTimestamp(selectedMemory.updated_at)})`
                          : "null",
                        true
                      ),
                      contractRow(
                        "deleted_at",
                        selectedMemory.deleted_at !== null
                          ? `${selectedMemory.deleted_at}${selectedMemory.deleted_reason !== null ? ` — reason: ${selectedMemory.deleted_reason}` : ""}`
                          : "null (Active)",
                        true
                      ),
                      selectedMemory.deleted_reason !== null &&
                        contractRow("deleted_reason", selectedMemory.deleted_reason, false),
                      contractRow("created_at", selectedMemory.created_at ?? "—", true),
                      contractRow("project", selectedMemory.project ?? "—", false),

                      h.row.prop("style", styles.contractFieldRow).children(
                        h.label
                          .prop("value", "session_id")
                          .prop("style", styles.contractKeyLabel),
                        h.label
                          .prop(
                            "value",
                            selectedMemory.session_id !== null
                              ? `${selectedMemory.session_id}${selectedMemory.session_title !== null ? ` (${selectedMemory.session_title})` : ""}`
                              : "—"
                          )
                          .prop("fontDesign", "monospaced")
                          .prop("textSelectable", true)
                          .prop("style", styles.contractValueLabel),
                        selectedMemory.session_id !== null &&
                          h.button
                            .prop("accessibilityIdentifier", "jump-to-source-session")
                            .prop("title", "Jump to Source Session")
                            .prop("buttonStyle", "borderedProminent")
                            .prop("style", styles.accentButton)
                            .prop("controlSize", "small")
                            .on("press", () =>
                              MemoriesPaneMessage.PressedJumpToSession({
                                sessionId: selectedMemory.session_id ?? ""
                              })
                            )
                      ),

                      contractRow("message_range", messageRange, true),
                      contractRow("anchors", selectedMemory.anchors ?? "—", true),

                      h.row.prop("style", styles.contractFieldRow).children(
                        h.label
                          .prop("value", "path")
                          .prop("style", styles.contractKeyLabel),
                        h.label
                          .prop("value", selectedMemory.path ?? "null (inline-only)")
                          .prop("fontDesign", "monospaced")
                          .prop("textSelectable", true)
                          .prop("style", styles.contractValueLabel),
                        selectedMemory.path !== null &&
                          h.row.prop("style", styles.filterChipRow).children(
                            h.button
                              .prop("accessibilityIdentifier", "memory-reveal-file")
                              .prop("title", "Reveal File")
                              .prop("buttonStyle", "bordered")
                              .prop("controlSize", "small")
                              .on("press", () =>
                                MemoriesPaneMessage.RequestedRevealFile({
                                  path: selectedMemory.path ?? "",
                                  sessionId: selectedMemory.session_id
                                })
                              ),
                            h.button
                              .prop("accessibilityIdentifier", "memory-open-editor")
                              .prop("title", "Open in Editor")
                              .prop("buttonStyle", "bordered")
                              .prop("controlSize", "small")
                              .on("press", () =>
                                MemoriesPaneMessage.RequestedOpenEditor({
                                  path: selectedMemory.path ?? "",
                                  sessionId: selectedMemory.session_id,
                                  memoryId: selectedMemory.id
                                })
                              )
                          )
                      )
                    ),

                  bodySection
                )
              )
          })()

    return h.row
      .prop("accessibilityIdentifier", "memories-pane")
      .prop("style", styles.workspaceSplit)
      .children(
        h.stack.prop("style", styles.sidebarPane).children(
          leftToolbar,
          h.divider,
          leftListBody
        ),
        h.divider,
        h.stack.prop("style", styles.detailPane).children(rightDetailBody)
      )
  }
})
