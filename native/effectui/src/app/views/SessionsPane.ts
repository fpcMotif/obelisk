// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as UiSchema from "effect/ui/UiSchema"
import type { SessionSummary } from "../schemas.js"
import { GetCatalogue, GetFacets } from "../services.js"
import {
  basenameOfPath,
  buildRowIdTable,
  formatFailureMessage,
  formatTimestamp,
  resolveListSelection,
  sourceDotStyle,
  styles
} from "../styles.js"
import { ui } from "../vocabulary.js"

export const INITIAL_CATALOGUE_LIMIT = 60
export const CATALOGUE_PAGE_STEP = 60

export const SessionsPanePropsSchema = Schema.Struct({
  selectedSessionId: Schema.NullOr(Schema.String),
  dbExists: Schema.Boolean,
  buildRunning: Schema.Boolean
})
export type SessionsPaneProps = typeof SessionsPanePropsSchema.Type

export const SessionsPaneModelSchema = Schema.Struct({
  searchQuery: Schema.String,
  source: Schema.String,
  project: Schema.String,
  quietOnly: Schema.Boolean,
  projectsExpanded: Schema.Boolean,
  limit: Schema.Number
})
export type SessionsPaneModel = typeof SessionsPaneModelSchema.Type

export const SessionsPaneEvent = UiSchema.TaggedEnum({
  SelectedSession: { sessionId: Schema.NullOr(Schema.String) },
  RequestedBuild: {}
})
export type SessionsPaneEvent = typeof SessionsPaneEvent.Type

export const SessionsPaneMessage = UiSchema.TaggedEnum({
  ChangedSearch: { query: Schema.String },
  SubmittedSearch: { query: Schema.String },
  ClearedSearch: {},
  SelectedSource: { source: Schema.String },
  SelectedProject: { project: Schema.String },
  ToggledProjectsDisclosure: { expanded: Schema.Boolean },
  ToggledQuiet: { quiet: Schema.Boolean },
  ResetFilters: {},
  LoadedMore: {},
  SelectedRow: { rowId: Schema.NullOr(Schema.String) },
  PressedRunBuild: {}
})
export type SessionsPaneMessage = typeof SessionsPaneMessage.Type

const SessionsPaneDef = ui({
  name: "SessionsPane",
  props: SessionsPanePropsSchema,
  model: SessionsPaneModelSchema,
  message: SessionsPaneMessage,
  events: SessionsPaneEvent,
  queries: {
    facets: {
      query: GetFacets,
      args: ({ model }) => ({
        source: model.source
      })
    },
    catalogue: {
      query: GetCatalogue,
      args: ({ model }) => ({
        query: model.searchQuery.trim(),
        source: model.source,
        project: model.project,
        quiet: model.quietOnly,
        limit: model.limit,
        offset: 0
      })
    }
  }
})

const renderSessionCard = SessionsPaneDef.fragment(
  (h, session: SessionSummary, selected: boolean, rowId: string) => {
    const title =
      session.title !== null && session.title.trim().length > 0
        ? session.title.trim()
        : "(Untitled session)"
    const projectLabel =
      session.project !== null && session.project.trim().length > 0
        ? basenameOfPath(session.project)
        : "No project"
    const branchLabel =
      session.git_branch !== null && session.git_branch.trim().length > 0
        ? session.git_branch.trim()
        : null
    const timestamp = formatTimestamp(session.ended_at ?? session.started_at)
    const snippet =
      session.fts_snippet !== null && session.fts_snippet.trim().length > 0
        ? session.fts_snippet.trim()
        : null

    return h.stack
      .key(rowId)
      .prop("accessibilityIdentifier", `session-row-${rowId}`)
      .prop("style", selected ? styles.sessionCardSelected : styles.sessionCard)
      .children(
        h.row.prop("style", styles.messageHeaderRow).children(
          h.label
            .prop("value", title)
            .prop("style", styles.cardTitle)
            .prop("lineLimit", 2),
          h.spacer,
          h.row.prop("style", styles.sourceTag).children(
            h.stack.prop("style", sourceDotStyle(session.source)),
            h.label
              .prop("value", session.source)
              .prop("style", styles.captionText)
          )
        ),
        h.row.prop("style", styles.filterChipRow).children(
          h.symbolLabel
            .prop("title", projectLabel)
            .prop("systemImage", "folder")
            .prop("style", styles.captionText),
          branchLabel !== null &&
            h.symbolLabel
              .prop("title", branchLabel)
              .prop("systemImage", "arrow.triangle.branch")
              .prop("style", styles.monoCaption),
          h.spacer,
          h.label
            .prop("value", `${session.message_count} turns`)
            .prop("style", styles.captionText)
        ),
        h.row.prop("style", styles.filterChipRow).children(
          h.label
            .prop("value", timestamp)
            .prop("style", styles.captionText),
          h.spacer,
          selected &&
            h.label
              .prop("value", "Selected")
              .prop("style", styles.pillAccent)
        ),
        snippet !== null &&
          h.stack.prop("style", styles.ftsSnippetBox).children(
            h.label
              .prop("value", "FTS5 Evidence Match")
              .prop("style", styles.captionText)
              .prop("bold", true),
            h.label
              .prop("value", snippet)
              .prop("style", styles.mutedText)
              .prop("lineLimit", 3)
          )
      )
  }
)

function collectSources(
  discovered: ReadonlyArray<string>,
  activeSource: string
): ReadonlyArray<string> {
  const seen = new Set<string>(["all"])
  const ordered: Array<string> = ["all"]
  for (const src of discovered) {
    const clean = src.trim()
    if (clean.length > 0 && !seen.has(clean)) {
      seen.add(clean)
      ordered.push(clean)
    }
  }
  if (activeSource !== "all" && !seen.has(activeSource)) {
    ordered.push(activeSource)
  }
  return ordered
}

export const SessionsPane = SessionsPaneDef.make({
  init: () => ({
    searchQuery: "",
    source: "all",
    project: "all",
    quietOnly: false,
    projectsExpanded: false,
    limit: INITIAL_CATALOGUE_LIMIT
  }),

  update: {
    ChangedSearch: ($, { query }) =>
      $.evolve({
        searchQuery: query,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    SubmittedSearch: ($, { query }) =>
      $.evolve({
        searchQuery: query,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    ClearedSearch: ($) =>
      $.evolve({
        searchQuery: "",
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    SelectedSource: ($, { source }) =>
      $.evolve({
        source,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    SelectedProject: ($, { project }) =>
      $.evolve({
        project,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    ToggledProjectsDisclosure: ($, { expanded }) =>
      $.evolve({ projectsExpanded: expanded }),

    ToggledQuiet: ($, { quiet }) =>
      $.evolve({
        quietOnly: quiet,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    ResetFilters: ($) =>
      $.evolve({
        searchQuery: "",
        source: "all",
        project: "all",
        quietOnly: false,
        limit: INITIAL_CATALOGUE_LIMIT
      }),

    LoadedMore: ($) =>
      $.evolve({
        limit: $.model.limit + CATALOGUE_PAGE_STEP
      }),

    SelectedRow: ($, { rowId }) => {
      if (rowId === null) {
        return $.emit(SessionsPaneEvent.SelectedSession({ sessionId: null }))
      }
      if ($.queries.catalogue._tag === "Success") {
        const table = buildRowIdTable(
          $.queries.catalogue.value.sessions.map((s) => s.id),
          "session"
        )
        const original = table.toOriginalId.get(rowId) ?? rowId
        return $.emit(SessionsPaneEvent.SelectedSession({ sessionId: original }))
      }
      return $.emit(SessionsPaneEvent.SelectedSession({ sessionId: rowId }))
    },

    PressedRunBuild: ($) => $.emit(SessionsPaneEvent.RequestedBuild())
  },

  view: (h, model) => {
    const facetsData =
      h.queries.facets._tag === "Success" ? h.queries.facets.value : null
    const sources = collectSources(facetsData?.sources ?? [], model.source)
    const projects = facetsData?.projects ?? []
    const catalogueQuietCount =
      h.queries.catalogue._tag === "Success"
        ? h.queries.catalogue.value.quiet_count
        : (facetsData?.quiet_sessions ?? 0)
    const hasActiveFilters =
      model.searchQuery.trim().length > 0 ||
      model.source !== "all" ||
      model.project !== "all" ||
      model.quietOnly

    const projectSummaryTitle =
      model.project === "all"
        ? `Projects (${projects.length || "All"})`
        : `Project: ${basenameOfPath(model.project)}`

    const toolbar = h.stack.prop("style", styles.filterToolbar).children(
      h.row.prop("style", styles.searchBox).children(
        h.symbolImage
          .prop("systemName", "magnifyingglass")
          .prop("accessibilityLabel", "Search icon")
          .prop("style", styles.captionText),
        h.textField
          .prop("accessibilityIdentifier", "sessions-search-field")
          .prop("accessibilityLabel", "Search sessions and messages")
          .prop("placeholder", "Search sessions & messages (FTS5)…")
          .prop("value", model.searchQuery)
          .prop("submitLabel", "search")
          .prop("textFieldStyle", "plain")
          .prop("style", styles.searchInput)
          .on("change", (query) => SessionsPaneMessage.ChangedSearch({ query }))
          .on("submit", (query) => SessionsPaneMessage.SubmittedSearch({ query })),
        model.searchQuery.length > 0 &&
          h.button
            .prop("accessibilityIdentifier", "sessions-search-clear")
            .prop("title", "Clear")
            .prop("buttonStyle", "borderless")
            .prop("style", styles.quietButton)
            .prop("controlSize", "small")
            .on("press", SessionsPaneMessage.ClearedSearch())
      ),

      h.scroll
        .prop("axis", "horizontal")
        .prop("scrollIndicators", "hidden")
        .prop("style", styles.horizontalScroll)
        .children(
          h.row.prop("style", styles.filterChipRow).children(
            sources.map((src) =>
              h.button
                .key(`src-${src}`)
                .prop("accessibilityIdentifier", `source-filter-${src}`)
                .prop("title", src === "all" ? "All sources" : src)
                .prop("buttonStyle", "borderless")
                .prop("style", model.source === src ? styles.filterButtonSelected : styles.filterButton)
                .prop("controlSize", "small")
                .on("press", SessionsPaneMessage.SelectedSource({ source: src }))
            )
          )
        ),

      h.disclosureGroup
        .prop("accessibilityIdentifier", "projects-filter-disclosure")
        .prop("title", projectSummaryTitle)
        .prop("isExpanded", model.projectsExpanded)
        .on("change", (expanded) =>
          SessionsPaneMessage.ToggledProjectsDisclosure({ expanded })
        )
        .children(
          h.stack.prop("style", { spacing: 4, alignment: "leading", padding: { top: 6 } }).children(
            h.button
              .key("proj-all")
              .prop("accessibilityIdentifier", "project-filter-all")
              .prop(
                "title",
                facetsData !== null
                  ? `All projects (${facetsData.total_sessions})`
                  : "All projects"
              )
              .prop("buttonStyle", "borderless")
              .prop("style", model.project === "all" ? styles.filterButtonSelected : styles.filterButton)
              .prop("controlSize", "small")
              .on("press", SessionsPaneMessage.SelectedProject({ project: "all" })),
            projects.map((proj) =>
              h.button
                .key(`proj-${proj.project}`)
                .prop("title", `${basenameOfPath(proj.project)} (${proj.session_count})`)
                .prop("buttonStyle", "borderless")
                .prop("style", model.project === proj.project ? styles.filterButtonSelected : styles.filterButton)
                .prop("controlSize", "small")
                .on(
                  "press",
                  SessionsPaneMessage.SelectedProject({ project: proj.project })
                )
            )
          )
        ),

      h.row.prop("style", styles.filterChipRow).children(
        h.checkbox
          .prop("accessibilityIdentifier", "quiet-sessions-toggle")
          .prop("style", styles.accentButton)
          .prop("title", `Quiet sessions (${catalogueQuietCount})`)
          .prop("checked", model.quietOnly)
          .prop("controlSize", "small")
          .on("change", (quiet) => SessionsPaneMessage.ToggledQuiet({ quiet })),
        h.spacer,
        hasActiveFilters &&
          h.button
            .prop("accessibilityIdentifier", "reset-session-filters")
            .prop("title", "Reset")
            .prop("buttonStyle", "borderless")
            .prop("style", styles.quietButton)
            .prop("controlSize", "small")
            .on("press", SessionsPaneMessage.ResetFilters())
      )
    )

    const body = AsyncResult.match(h.queries.catalogue, {
      onInitial: () =>
        h.stack.prop("style", styles.emptyState).children(
          h.progress
            .prop("title", "Loading session catalogue…")
            .prop("progressViewStyle", "circular")
        ),

      onFailure: (failure) =>
        h.stack.prop("style", styles.emptyState).children(
          h.symbolImage
            .prop("systemName", "exclamationmark.triangle.fill")
            .prop("accessibilityLabel", "Catalogue query error")
            .prop("style", styles.errorText),
          h.label
            .prop("value", "Unable to load sessions catalogue")
            .prop("style", styles.cardTitle),
          h.label
            .prop("value", formatFailureMessage(failure, (err) => err.message))
            .prop("style", styles.mutedText)
            .prop("textSelectable", true),
          h.button
            .prop("title", "Run obelisk --build")
            .prop("buttonStyle", "borderedProminent")
            .prop("style", styles.accentButton)
            .prop("disabled", h.props.buildRunning)
            .on("press", SessionsPaneMessage.PressedRunBuild())
        ),

      onSuccess: ({ value: catalogue, waiting }) => {
        if (!h.props.dbExists) {
          return h.stack
            .prop("accessibilityIdentifier", "sessions-onboarding-empty")
            .prop("style", styles.emptyState)
            .children(
              h.symbolImage
                .prop("systemName", "internaldrive")
                .prop("accessibilityLabel", "No index database")
                .prop("style", styles.paneTitle),
              h.label
                .prop("value", "No Obelisk SQLite index yet")
                .prop("style", styles.cardTitle),
              h.label
                .prop(
                  "value",
                  "Build your local session evidence database to search and audit coding-agent transcripts."
                )
                .prop("style", styles.mutedText)
                .prop("multilineTextAlignment", "center"),
              h.button
                .prop("accessibilityIdentifier", "onboarding-run-build")
                .prop("title", h.props.buildRunning ? "Building Index…" : "Run obelisk --build")
                .prop("buttonStyle", "borderedProminent")
                .prop("style", styles.accentButton)
                .prop("disabled", h.props.buildRunning)
                .on("press", SessionsPaneMessage.PressedRunBuild())
            )
        }

        if (catalogue.sessions.length === 0) {
          return h.stack
            .prop("accessibilityIdentifier", "sessions-empty-state")
            .prop("style", styles.emptyState)
            .children(
              h.symbolImage
                .prop("systemName", hasActiveFilters ? "magnifyingglass" : "tray")
                .prop("accessibilityLabel", "No sessions")
                .prop("style", styles.paneTitle),
              h.label
                .prop(
                  "value",
                  hasActiveFilters ? "No matching sessions" : "No indexed sessions found"
                )
                .prop("style", styles.cardTitle),
              h.label
                .prop(
                  "value",
                  hasActiveFilters
                    ? "Adjust your FTS5 query, source, project, or quiet-session filter."
                    : "Run an index build to discover local transcripts."
                )
                .prop("style", styles.mutedText)
                .prop("multilineTextAlignment", "center"),
              hasActiveFilters
                ? h.button
                    .prop("title", "Reset Filters")
                    .prop("buttonStyle", "bordered")
                    .on("press", SessionsPaneMessage.ResetFilters())
                : h.button
                    .prop("accessibilityIdentifier", "empty-run-build")
                    .prop("title", h.props.buildRunning ? "Building Index…" : "Run obelisk --build")
                    .prop("buttonStyle", "borderedProminent")
                    .prop("style", styles.accentButton)
                    .prop("disabled", h.props.buildRunning)
                    .on("press", SessionsPaneMessage.PressedRunBuild())
            )
        }

        const rowTable = buildRowIdTable(
          catalogue.sessions.map((s) => s.id),
          "session"
        )
        const currentSelection = resolveListSelection(
          h.props.selectedSessionId,
          rowTable.toRowId
        )

        return h.stack.prop("style", styles.appShell).children(
          h.list
            .prop("accessibilityIdentifier", "sessions-catalogue-list")
            .prop("style", styles.fullList)
            .prop("rowIDs", rowTable.rowIds)
            .prop("selection", currentSelection)
            .on("select", (rowId) => SessionsPaneMessage.SelectedRow({ rowId }))
            .children(
              catalogue.sessions.map((session, idx) => {
                const rowId = rowTable.rowIds[idx] ?? `session-${idx}`
                return h.lazy(
                  renderSessionCard,
                  session,
                  session.id === h.props.selectedSessionId,
                  rowId
                )
              })
            ),
          h.divider,
          h.row.prop("style", styles.footerBar).children(
            h.label
              .prop(
                "value",
                waiting
                  ? `Updating… (${catalogue.sessions.length} of ${catalogue.total_count})`
                  : `Showing ${catalogue.sessions.length} of ${catalogue.total_count}`
              )
              .prop("style", styles.captionText),
            h.spacer,
            catalogue.has_more &&
              h.button
                .prop("accessibilityIdentifier", "sessions-load-more")
                .prop("title", "Load more")
                .prop("buttonStyle", "bordered")
                .prop("controlSize", "small")
                .on("press", SessionsPaneMessage.LoadedMore())
          )
        )
      }
    })

    return h.stack
      .prop("accessibilityIdentifier", "sessions-pane")
      .prop("style", styles.sidebarPane)
      .children(toolbar, h.divider, body)
  }
})
