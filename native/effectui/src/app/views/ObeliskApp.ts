// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Stream from "effect/Stream"
import * as Command from "effect/ui/Command"
import * as Subscription from "effect/ui/Subscription"
import * as UiSchema from "effect/ui/UiSchema"
import { BuildResultSchema } from "../schemas.js"
import {
  GetBootstrap,
  GetFacets,
  RunBuild,
  watchDatabaseChanges
} from "../services.js"
import {
  formatDurationMs,
  formatFailureMessage,
  styles
} from "../styles.js"
import { ui } from "../vocabulary.js"
import { MemoriesPane, MemoriesPaneEvent } from "./MemoriesPane.js"
import {
  NoticeToneSchema,
  SessionDetailPane
} from "./SessionDetailPane.js"
import { SessionsPane, SessionsPaneEvent } from "./SessionsPane.js"
import { SettingsSheet, SettingsSheetEvent } from "./SettingsSheet.js"

export const WorkspaceModeSchema = Schema.Literals(["sessions", "memories"])
export type WorkspaceMode = typeof WorkspaceModeSchema.Type

export const StatusBannerSchema = Schema.Struct({
  tone: NoticeToneSchema,
  text: Schema.String
})
export type StatusBanner = typeof StatusBannerSchema.Type

export const ObeliskAppModelSchema = Schema.Struct({
  mode: WorkspaceModeSchema,
  selectedSessionId: Schema.NullOr(Schema.String),
  settingsOpen: Schema.Boolean,
  dbRevision: Schema.Number,
  banner: Schema.NullOr(StatusBannerSchema)
})
export type ObeliskAppModel = typeof ObeliskAppModelSchema.Type

export const ObeliskAppMessage = UiSchema.TaggedEnum({
  SwitchedMode: { mode: WorkspaceModeSchema },
  SelectedSession: { sessionId: Schema.NullOr(Schema.String) },
  JumpedToSession: { sessionId: Schema.String },
  SetSettingsOpen: { open: Schema.Boolean },
  PressedRebuildIndex: {},
  CompletedRebuildIndex: { result: BuildResultSchema },
  DatabaseChanged: { revision: Schema.Number },
  ReceivedNotice: { tone: NoticeToneSchema, text: Schema.String },
  DismissedBanner: {}
})
export type ObeliskAppMessage = typeof ObeliskAppMessage.Type

const ObeliskAppDef = ui({
  name: "ObeliskApp",
  model: ObeliskAppModelSchema,
  message: ObeliskAppMessage,
  queries: {
    bootstrap: {
      query: GetBootstrap,
      args: () => ({})
    },
    facets: {
      query: GetFacets,
      args: () => ({ source: "all" })
    }
  }
})

export const ObeliskApp = ObeliskAppDef.make({
  init: () => ({
    mode: "sessions" as const,
    selectedSessionId: null,
    settingsOpen: false,
    dbRevision: 0,
    banner: null
  }),

  subscriptions: () => [
    Subscription.make(
      "db-live-refresh",
      watchDatabaseChanges.pipe(
        Stream.map((revision) => ObeliskAppMessage.DatabaseChanged({ revision }))
      )
    )
  ],

  update: {
    SwitchedMode: ($, { mode }) => $.evolve({ mode }),

    SelectedSession: ($, { sessionId }) =>
      $.evolve({ selectedSessionId: sessionId }),

    JumpedToSession: ($, { sessionId }) =>
      $.evolve({
        mode: "sessions",
        selectedSessionId: sessionId
      }),

    SetSettingsOpen: ($, { open }) => $.evolve({ settingsOpen: open }),

    PressedRebuildIndex: ($) =>
      $.run(
        RunBuild.make().pipe(
          Command.map((result) => ObeliskAppMessage.CompletedRebuildIndex({ result }))
        )
      ),

    CompletedRebuildIndex: ($, { result }) =>
      $.evolve({
        banner: {
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? `Index rebuild finished in ${formatDurationMs(result.duration_ms)}${result.db !== null ? ` (${result.db})` : ""}`
            : `Index rebuild failed: ${result.error ?? "Unknown error"}`
        }
      }),

    DatabaseChanged: ($, { revision }) =>
      $.evolve({ dbRevision: revision }),

    ReceivedNotice: ($, { tone, text }) =>
      $.evolve({
        banner: { tone, text }
      }),

    DismissedBanner: ($) => $.evolve({ banner: null })
  },

  view: (h, model) => {
    const buildRunning = h.isRunning(RunBuild)
    const bootstrap =
      h.queries.bootstrap._tag === "Success" ? h.queries.bootstrap.value : null
    const facets =
      h.queries.facets._tag === "Success" ? h.queries.facets.value : null

    const dbExists = bootstrap?.db_exists ?? true
    const sessionsTabTitle =
      facets !== null ? `Sessions (${facets.total_sessions})` : "Sessions"
    const memoriesTabTitle =
      facets !== null ? `Memories (${facets.active_memories})` : "Memories"

    const dbStatusPill = AsyncResult.match(h.queries.bootstrap, {
      onInitial: () =>
        h.label
          .prop("value", "Checking DB…")
          .prop("style", styles.pillNeutral),

      onFailure: (failure) =>
        h.label
          .prop("value", `DB Error: ${formatFailureMessage(failure, (err) => err.message)}`)
          .prop("lineLimit", 1)
          .prop("style", styles.pillError),

      onSuccess: ({ value: info }) =>
        h.row.prop("style", styles.filterChipRow).children(
          h.label
            .prop("accessibilityIdentifier", "header-db-status-pill")
            .prop("value", info.db_exists ? "SQLite Ready" : "No Index DB")
            .prop("style", info.db_exists ? styles.pillOk : styles.pillWarn),
          h.label
            .prop("accessibilityIdentifier", "header-layout-badge")
            .prop("value", `layout:${info.layout}`)
            .prop("fontDesign", "monospaced")
            .prop("style", styles.pillNeutral)
        )
    })

    const headerBar = h.row
      .prop("accessibilityIdentifier", "obelisk-header-bar")
      .prop("style", styles.headerBar)
      .children(
        h.row.prop("style", styles.headerCluster).children(
          h.symbolImage
            .prop("systemName", "cylinder.split.1x2")
            .prop("accessibilityLabel", "Obelisk icon")
            .prop("style", styles.appTitle),
          h.label
            .prop("value", "Obelisk")
            .prop("accessibilityHeading", true)
            .prop("bold", true)
            .prop("style", styles.appTitle)
        ),

        h.row.prop("style", styles.filterChipRow).children(
          h.button
            .prop("accessibilityIdentifier", "mode-sessions-button")
            .prop("title", sessionsTabTitle)
            .prop("buttonStyle", "borderless")
            .prop("style", model.mode === "sessions" ? styles.filterButtonSelected : styles.filterButton)
            .prop("controlSize", "small")
            .prop("keyboardShortcut", { key: "1", modifiers: ["command"] })
            .on("press", ObeliskAppMessage.SwitchedMode({ mode: "sessions" })),
          h.button
            .prop("accessibilityIdentifier", "mode-memories-button")
            .prop("title", memoriesTabTitle)
            .prop("buttonStyle", "borderless")
            .prop("style", model.mode === "memories" ? styles.filterButtonSelected : styles.filterButton)
            .prop("controlSize", "small")
            .prop("keyboardShortcut", { key: "2", modifiers: ["command"] })
            .on("press", ObeliskAppMessage.SwitchedMode({ mode: "memories" }))
        ),

        h.spacer,

        dbStatusPill,

        buildRunning &&
          h.progress
            .prop("accessibilityIdentifier", "header-build-progress")
            .prop("progressViewStyle", "circular")
            .prop("controlSize", "small"),

        h.button
          .prop("accessibilityIdentifier", "header-rebuild-button")
          .prop("title", buildRunning ? "Indexing…" : "Rebuild Index")
          .prop("buttonStyle", "bordered")
          .prop("controlSize", "small")
          .prop("disabled", buildRunning)
          .prop("keyboardShortcut", { key: "r", modifiers: ["command", "shift"] })
          .on("press", ObeliskAppMessage.PressedRebuildIndex()),

        h.button
          .prop("accessibilityIdentifier", "header-settings-button")
          .prop("title", "Settings")
          .prop("buttonStyle", "bordered")
          .prop("controlSize", "small")
          .prop("keyboardShortcut", { key: "s", modifiers: ["command", "shift"] })
          .on("press", ObeliskAppMessage.SetSettingsOpen({ open: true }))
      )

    const statusBanner =
      model.banner !== null
        ? h.row
            .prop("accessibilityIdentifier", "obelisk-status-banner")
            .prop(
              "style",
              model.banner.tone === "ok"
                ? styles.bannerOk
                : model.banner.tone === "error"
                  ? styles.bannerError
                  : styles.bannerInfo
            )
            .children(
              h.symbolImage
                .prop(
                  "systemName",
                  model.banner.tone === "ok"
                    ? "checkmark.circle.fill"
                    : model.banner.tone === "error"
                      ? "exclamationmark.triangle.fill"
                      : "info.circle.fill"
                )
                .prop("accessibilityLabel", `Status: ${model.banner.tone}`)
                .prop(
                  "style",
                  model.banner.tone === "ok"
                    ? styles.okText
                    : model.banner.tone === "error"
                      ? styles.errorText
                      : styles.bodyText
                ),
              h.label
                .prop("value", model.banner.text)
                .prop("textSelectable", true)
                .prop(
                  "style",
                  model.banner.tone === "ok"
                    ? styles.okText
                    : model.banner.tone === "error"
                      ? styles.errorText
                      : styles.bodyText
                ),
              h.spacer,
              h.button
                .prop("accessibilityIdentifier", "dismiss-status-banner")
                .prop("title", "Dismiss")
                .prop("buttonStyle", "borderless")
                .prop("style", styles.quietButton)
                .prop("controlSize", "small")
                .on("press", ObeliskAppMessage.DismissedBanner())
            )
        : null

    const workspaceContent =
      model.mode === "sessions"
        ? h.row
            .prop("accessibilityIdentifier", "sessions-workspace-split")
            .prop("style", styles.workspaceSplit)
            .children(
              SessionsPane(h, {
                key: "sessions-pane",
                props: {
                  selectedSessionId: model.selectedSessionId,
                  dbExists,
                  buildRunning
                },
                onEmit: (event) =>
                  SessionsPaneEvent.match(event, {
                    SelectedSession: ({ sessionId }) =>
                      ObeliskAppMessage.SelectedSession({ sessionId }),
                    RequestedBuild: () => ObeliskAppMessage.PressedRebuildIndex()
                  })
              }),
              h.divider,
              SessionDetailPane(h, {
                key: "session-detail-pane",
                props: {
                  sessionId: model.selectedSessionId
                },
                onEmit: ({ tone, text }) =>
                  ObeliskAppMessage.ReceivedNotice({ tone, text })
              })
            )
        : MemoriesPane(h, {
            key: "memories-pane",
            onEmit: (event) =>
              MemoriesPaneEvent.match(event, {
                JumpToSession: ({ sessionId }) =>
                  ObeliskAppMessage.JumpedToSession({ sessionId }),
                StatusNotice: ({ tone, text }) =>
                  ObeliskAppMessage.ReceivedNotice({ tone, text })
              })
          })

    const mainShell = h.stack
      .prop("accessibilityIdentifier", "obelisk-main-shell")
      .prop("style", styles.appShell)
      .children(
        headerBar,
        h.divider,
        statusBanner !== null && statusBanner,
        workspaceContent
      )

    // CRITICAL effect-swiftui invariant: <sheet> MUST be a direct child of <zStack>.
    return h.zStack
      .prop("accessibilityIdentifier", "obelisk-root-zstack")
      .prop("style", styles.rootZStack)
      .children(
        mainShell,
        h.sheet
          .prop("isPresented", model.settingsOpen)
          .on("dismissed", ObeliskAppMessage.SetSettingsOpen({ open: false }))
          .children(
            model.settingsOpen &&
              SettingsSheet(h, {
                key: "settings-sheet",
                props: { parentBuildRunning: buildRunning },
                onEmit: (event) =>
                  SettingsSheetEvent.match(event, {
                    Closed: () =>
                      ObeliskAppMessage.SetSettingsOpen({ open: false }),
                    StatusNotice: ({ tone, text }) =>
                      ObeliskAppMessage.ReceivedNotice({ tone, text })
                  })
              })
          )
      )
  }
})
