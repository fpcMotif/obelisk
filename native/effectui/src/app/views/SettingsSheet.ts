// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Command from "effect/ui/Command"
import * as UiSchema from "effect/ui/UiSchema"
import {
  ActionResultSchema,
  BuildResultSchema,
  SpotlightResultSchema,
  type StorageLayout
} from "../schemas.js"
import {
  CopySnippet,
  GetBootstrap,
  RevealPath,
  RunBuild,
  SetSpotlightExcluded
} from "../services.js"
import {
  formatBytes,
  formatDurationMs,
  formatFailureMessage,
  styles
} from "../styles.js"
import { ui } from "../vocabulary.js"
import { NoticeToneSchema } from "./SessionDetailPane.js"

export const SettingsSheetPropsSchema = Schema.Struct({
  parentBuildRunning: Schema.Boolean
})
export type SettingsSheetProps = typeof SettingsSheetPropsSchema.Type

export const SettingsSheetModelSchema = Schema.Struct({
  lastBuildResult: Schema.NullOr(BuildResultSchema),
  lastSpotlightResult: Schema.NullOr(SpotlightResultSchema)
})
export type SettingsSheetModel = typeof SettingsSheetModelSchema.Type

export const SettingsSheetEvent = UiSchema.TaggedEnum({
  Closed: {},
  StatusNotice: { tone: NoticeToneSchema, text: Schema.String }
})
export type SettingsSheetEvent = typeof SettingsSheetEvent.Type

export const SettingsSheetMessage = UiSchema.TaggedEnum({
  PressedClose: {},
  RequestedCopy: { text: Schema.String },
  RequestedReveal: { path: Schema.String, label: Schema.String },
  CompletedReveal: { label: Schema.String, result: ActionResultSchema },
  ToggledSpotlight: { excluded: Schema.Boolean },
  CompletedSpotlight: { result: SpotlightResultSchema },
  PressedRebuild: {},
  CompletedRebuild: { result: BuildResultSchema }
})
export type SettingsSheetMessage = typeof SettingsSheetMessage.Type

function describeStorageLayout(layout: StorageLayout): string {
  switch (layout) {
    case "custom":
      return "custom (OBELISK_HOME)"
    case "xdg":
      return "xdg (OBELISK_USE_XDG=1)"
    case "legacy":
      return "legacy (~/.obelisk)"
  }
}

const SettingsSheetDef = ui({
  name: "SettingsSheet",
  props: SettingsSheetPropsSchema,
  model: SettingsSheetModelSchema,
  message: SettingsSheetMessage,
  events: SettingsSheetEvent,
  queries: {
    bootstrap: {
      query: GetBootstrap,
      args: () => ({})
    }
  }
})

export const SettingsSheet = SettingsSheetDef.make({
  init: () => ({
    lastBuildResult: null,
    lastSpotlightResult: null
  }),

  update: {
    PressedClose: ($) => $.emit(SettingsSheetEvent.Closed()),

    RequestedCopy: ($, { text }) =>
      $.run(CopySnippet.make({ text }).pipe(Command.asNoop)),

    RequestedReveal: ($, { path, label }) =>
      $.run(
        RevealPath.make({ path, sessionId: null }).pipe(
          Command.map((result) =>
            SettingsSheetMessage.CompletedReveal({ label, result })
          )
        )
      ),

    CompletedReveal: ($, { label, result }) =>
      $.emit(
        SettingsSheetEvent.StatusNotice({
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? (result.message ?? `${label} revealed in Finder`)
            : `${label} failed: ${result.error ?? "Unknown error"}`
        })
      ),

    ToggledSpotlight: ($, { excluded }) =>
      $.run(
        SetSpotlightExcluded.make({ excluded }).pipe(
          Command.map((result) => SettingsSheetMessage.CompletedSpotlight({ result }))
        )
      ),

    CompletedSpotlight: ($, { result }) =>
      $.evolve({ lastSpotlightResult: result }).emit(
        SettingsSheetEvent.StatusNotice({
          tone: result.error === null ? "ok" : "error",
          text:
            result.error !== null
              ? `Spotlight exclusion update failed: ${result.error}`
              : result.excluded
                ? `Spotlight exclusion enabled (${result.marker_path})`
                : "Spotlight exclusion removed"
        })
      ),

    PressedRebuild: ($) =>
      $.run(
        RunBuild.make().pipe(
          Command.map((result) => SettingsSheetMessage.CompletedRebuild({ result }))
        )
      ),

    CompletedRebuild: ($, { result }) =>
      $.evolve({ lastBuildResult: result }).emit(
        SettingsSheetEvent.StatusNotice({
          tone: result.ok ? "ok" : "error",
          text: result.ok
            ? `Index rebuild completed in ${formatDurationMs(result.duration_ms)}`
            : `Index rebuild failed: ${result.error ?? "Unknown error"}`
        })
      )
  },

  view: (h, model) => {
    const buildRunning = h.isRunning(RunBuild) || h.props.parentBuildRunning
    const spotlightRunning = h.isRunning(SetSpotlightExcluded)

    const pathRow = (
      title: string,
      pathValue: string,
      revealId: string | null
    ) =>
      h.row.prop("style", styles.sheetRow).children(
        h.label
          .prop("value", title)
          .prop("style", styles.contractKeyLabel),
        h.label
          .prop("value", pathValue)
          .prop("fontDesign", "monospaced")
          .prop("textSelectable", true)
          .prop("lineLimit", 1)
          .prop("truncationMode", "middle")
          .prop("style", styles.contractValueLabel),
        h.button
          .prop("title", "Copy")
          .prop("buttonStyle", "bordered")
          .prop("controlSize", "small")
          .on("press", SettingsSheetMessage.RequestedCopy({ text: pathValue })),
        revealId !== null &&
          h.button
            .prop("accessibilityIdentifier", revealId)
            .prop("title", revealId === "reveal-db-path" ? "Reveal in Finder" : "Reveal")
            .prop("buttonStyle", "bordered")
            .prop("controlSize", "small")
            .on("press", () =>
              SettingsSheetMessage.RequestedReveal({
                path: pathValue,
                label: title
              })
            )
      )

    const body = AsyncResult.match(h.queries.bootstrap, {
      onInitial: () =>
        h.stack.prop("style", styles.sheetSectionCard).children(
          h.progress
            .prop("title", "Reading local storage diagnostics…")
            .prop("progressViewStyle", "circular")
        ),

      onFailure: (failure) =>
        h.stack.prop("style", styles.sheetSectionCard).children(
          h.label
            .prop(
              "value",
              `Failed to load bootstrap diagnostics: ${formatFailureMessage(failure, (err) => err.message)}`
            )
            .prop("style", styles.errorText)
            .prop("textSelectable", true)
        ),

      onSuccess: ({ value: bootstrap }) =>
        h.stack.prop("style", { spacing: 12, alignment: "leading", maxWidth: "fill" }).children(
          bootstrap.settings_error !== null &&
            h.row
              .prop("accessibilityIdentifier", "settings-error-banner")
              .prop("style", styles.bannerWarn)
              .children(
                h.symbolImage
                  .prop("systemName", "exclamationmark.triangle.fill")
                  .prop("accessibilityLabel", "Settings warning")
                  .prop("style", styles.warnText),
                h.label
                  .prop("value", `settings.json issue: ${bootstrap.settings_error}`)
                  .prop("textSelectable", true)
                  .prop("style", styles.warnText)
              ),

          h.stack
            .prop("accessibilityIdentifier", "storage-paths-section")
            .prop("style", styles.sheetSectionCard)
            .children(
              h.row.prop("style", styles.sheetRow).children(
                h.label
                  .prop("value", "Storage Layout & Resolved Paths")
                  .prop("style", styles.cardTitle),
                h.spacer,
                h.label
                  .prop("value", describeStorageLayout(bootstrap.layout))
                  .prop("style", styles.pillAccent),
                h.label
                  .prop("value", bootstrap.db_exists ? "DB Exists" : "DB Missing")
                  .prop("style", bootstrap.db_exists ? styles.pillOk : styles.pillWarn)
              ),
              h.divider,
              pathRow("db_path", bootstrap.db_path, "reveal-db-path"),
              pathRow("settings_path", bootstrap.settings_path, "reveal-settings-path"),
              pathRow("data_dir", bootstrap.data_dir, "reveal-data-dir"),
              pathRow("config_dir", bootstrap.config_dir, "reveal-config-dir"),
              pathRow("writer_lock_path", bootstrap.writer_lock_path, null),
              h.divider,
              h.row.prop("style", styles.sheetRow).children(
                h.labeledContent
                  .prop("title", "DB Size")
                  .prop("value", `${formatBytes(bootstrap.db_size_bytes)} (${bootstrap.db_size_bytes} B)`),
                h.spacer,
                h.labeledContent
                  .prop("title", "WAL Size")
                  .prop("value", `${formatBytes(bootstrap.wal_size_bytes)} (${bootstrap.wal_size_bytes} B)`),
                h.spacer,
                h.labeledContent
                  .prop("title", "Editor Scheme")
                  .prop("value", bootstrap.editor_scheme)
              )
            ),

          h.stack
            .prop("accessibilityIdentifier", "spotlight-exclusion-section")
            .prop("style", styles.sheetSectionCard)
            .children(
              h.label
                .prop("value", "macOS Spotlight WAL Contention Guard")
                .prop("style", styles.cardTitle),
              h.label
                .prop(
                  "value",
                  "Places a .metadata_never_index marker inside data_dir so Spotlight (mds_stores) never contends on active SQLite WAL frames."
                )
                .prop("style", styles.mutedText),
              h.checkbox
                .prop("accessibilityIdentifier", "spotlight-excluded-checkbox")
                .prop("title", "Exclude data directory from Spotlight (.metadata_never_index)")
                .prop("checked", bootstrap.spotlight_excluded)
                .prop("disabled", spotlightRunning)
                .on("change", (excluded) =>
                  SettingsSheetMessage.ToggledSpotlight({ excluded })
                ),
              model.lastSpotlightResult !== null &&
                h.label
                  .prop(
                    "value",
                    model.lastSpotlightResult.error !== null
                      ? `Error: ${model.lastSpotlightResult.error}`
                      : model.lastSpotlightResult.excluded
                        ? `Marker active at ${model.lastSpotlightResult.marker_path}`
                        : "Spotlight exclusion marker removed"
                  )
                  .prop("fontDesign", "monospaced")
                  .prop("textSelectable", true)
                  .prop(
                    "style",
                    model.lastSpotlightResult.error !== null
                      ? styles.errorText
                      : styles.captionText
                  )
            ),

          h.stack
            .prop("accessibilityIdentifier", "sqlite-pragmas-section")
            .prop("style", styles.sheetSectionCard)
            .children(
              h.row.prop("style", styles.sheetRow).children(
                h.label
                  .prop("value", "Read-Only SQLite WAL Diagnostics")
                  .prop("style", styles.cardTitle),
                h.spacer,
                h.label
                  .prop(
                    "value",
                    bootstrap.sqlite_pragmas.query_only === 1
                      ? "query_only = 1 (Read-Only)"
                      : `query_only = ${bootstrap.sqlite_pragmas.query_only}`
                  )
                  .prop(
                    "style",
                    bootstrap.sqlite_pragmas.query_only === 1
                      ? styles.pillOk
                      : styles.pillNeutral
                  )
              ),
              h.divider,
              h.row.prop("style", styles.sheetRow).children(
                h.labeledContent
                  .prop("title", "journal_mode")
                  .prop("value", bootstrap.sqlite_pragmas.journal_mode),
                h.spacer,
                h.labeledContent
                  .prop("title", "busy_timeout")
                  .prop("value", `${bootstrap.sqlite_pragmas.busy_timeout} ms`),
                h.spacer,
                h.labeledContent
                  .prop("title", "cache_size")
                  .prop("value", String(bootstrap.sqlite_pragmas.cache_size)),
                h.spacer,
                h.labeledContent
                  .prop("title", "mmap_size")
                  .prop("value", formatBytes(bootstrap.sqlite_pragmas.mmap_size))
              )
            ),

          h.stack
            .prop("accessibilityIdentifier", "index-rebuild-section")
            .prop("style", styles.sheetSectionCard)
            .children(
              h.row.prop("style", styles.sheetRow).children(
                h.label
                  .prop("value", "Index Maintenance (obelisk --build)")
                  .prop("style", styles.cardTitle),
                h.spacer,
                h.button
                  .prop("accessibilityIdentifier", "settings-run-build")
                  .prop("title", buildRunning ? "Rebuilding Index…" : "Rebuild Index")
                  .prop("buttonStyle", "borderedProminent")
                  .prop("disabled", buildRunning)
                  .on("press", SettingsSheetMessage.PressedRebuild())
              ),
              h.label
                .prop(
                  "value",
                  "Runs the Obelisk CLI indexer out-of-process while this app maintains strictly read-only SQLite access."
                )
                .prop("style", styles.mutedText),
              buildRunning &&
                h.progress
                  .prop("accessibilityIdentifier", "settings-build-progress")
                  .prop("title", "Running obelisk --build…")
                  .prop("progressViewStyle", "linear"),
              model.lastBuildResult !== null &&
                h.stack.prop("style", styles.codeSurface).children(
                  h.label
                    .prop(
                      "value",
                      model.lastBuildResult.ok
                        ? `Build succeeded in ${formatDurationMs(model.lastBuildResult.duration_ms)}${model.lastBuildResult.db !== null ? ` — DB: ${model.lastBuildResult.db}` : ""}`
                        : `Build failed (${formatDurationMs(model.lastBuildResult.duration_ms)}): ${model.lastBuildResult.error ?? "Unknown error"}`
                    )
                    .prop("fontDesign", "monospaced")
                    .prop("textSelectable", true)
                    .prop(
                      "style",
                      model.lastBuildResult.ok ? styles.okText : styles.errorText
                    )
                )
            )
        )
    })

    return h.scroll.prop("style", styles.fullScroll).children(
      h.stack
        .prop("accessibilityIdentifier", "settings-sheet")
        .prop("style", styles.sheetContainer)
        .children(
          h.row.prop("style", styles.sheetRow).children(
            h.label
              .prop("value", "Settings & Storage Diagnostics")
              .prop("accessibilityHeading", true)
              .prop("style", styles.paneTitle),
            h.spacer,
            h.button
              .prop("accessibilityIdentifier", "settings-close-button")
              .prop("title", "Done")
              .prop("buttonStyle", "borderedProminent")
              .prop("keyboardShortcut", { key: "escape" })
              .on("press", SettingsSheetMessage.PressedClose())
          ),
          h.divider,
          body
        )
    )
  }
})
