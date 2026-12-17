// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Context from "effect/Context"
import * as Effect from "effect/Effect"
import * as Layer from "effect/Layer"
import * as Reactivity from "effect/reactivity/Reactivity"
import * as Schema from "effect/Schema"
import * as Stream from "effect/Stream"
import * as Command from "effect/ui/Command"
import * as Query from "effect/ui/Query"
import {
  ActionResultSchema,
  type ActionResult,
  BuildResultSchema,
  type BuildResult,
  type CatalogueInput,
  CatalogueResultSchema,
  type CatalogueResult,
  type DatabaseChangeResult,
  type FacetsInput,
  FacetsResultSchema,
  type FacetsResult,
  type MemoriesInput,
  MemoriesResultSchema,
  type MemoriesResult,
  type MemoryBodyInput,
  MemoryBodyResultSchema,
  type MemoryBodyResult,
  type OpenFileRefInput,
  type RevealPathInput,
  type SessionRowsInput,
  type SessionRowsResult,
  SettingsBootstrapSchema,
  type SettingsBootstrap,
  type SpotlightInput,
  SpotlightResultSchema,
  type SpotlightResult,
  type SubagentRowsInput,
  type SubagentRowsResult,
  type WaitDatabaseChangeInput
} from "./schemas.js"
import {
  AssembledSessionDetailSchema,
  AssembledSubagentDetailSchema
} from "./session-detail-types.js"
import {
  assembleSessionDetail,
  assembleSubagentDetail
} from "./session-detail.js"

/**
 * Canonical native service channel names bridged by `effect-swiftui` on macOS
 * (and mocked or backed by `bun:sqlite` in automated tests or other hosts).
 */
export const OBELISK_SERVICE_NAMES = {
  getBootstrap: "Obelisk.GetBootstrap",
  queryCatalogue: "Obelisk.QueryCatalogue",
  queryFacets: "Obelisk.QueryFacets",
  querySessionRows: "Obelisk.QuerySessionRows",
  querySubagentRows: "Obelisk.QuerySubagentRows",
  queryMemories: "Obelisk.QueryMemories",
  readMemoryBody: "Obelisk.ReadMemoryBody",
  waitDatabaseChange: "Obelisk.WaitDatabaseChange",
  revealPath: "Obelisk.RevealPath",
  openFileRef: "Obelisk.OpenFileRef",
  runBuild: "Obelisk.RunBuild",
  setSpotlightExcluded: "Obelisk.SetSpotlightExcluded"
} as const

export class HostBridgeError extends Schema.TaggedError<HostBridgeError>()(
  "HostBridgeError",
  {
    message: Schema.String
  }
) {}

export interface ObeliskHostImpl {
  readonly getBootstrap: () => Effect.Effect<SettingsBootstrap, HostBridgeError>
  readonly queryCatalogue: (input: CatalogueInput) => Effect.Effect<CatalogueResult, HostBridgeError>
  readonly queryFacets: (input: FacetsInput) => Effect.Effect<FacetsResult, HostBridgeError>
  readonly querySessionRows: (input: SessionRowsInput) => Effect.Effect<SessionRowsResult, HostBridgeError>
  readonly querySubagentRows: (input: SubagentRowsInput) => Effect.Effect<SubagentRowsResult, HostBridgeError>
  readonly queryMemories: (input: MemoriesInput) => Effect.Effect<MemoriesResult, HostBridgeError>
  readonly readMemoryBody: (input: MemoryBodyInput) => Effect.Effect<MemoryBodyResult, HostBridgeError>
  readonly waitDatabaseChange: (input: WaitDatabaseChangeInput) => Effect.Effect<DatabaseChangeResult, HostBridgeError>
  readonly revealPath: (input: RevealPathInput) => Effect.Effect<ActionResult, HostBridgeError>
  readonly openFileRef: (input: OpenFileRefInput) => Effect.Effect<ActionResult, HostBridgeError>
  readonly runBuild: () => Effect.Effect<BuildResult, HostBridgeError>
  readonly setSpotlightExcluded: (input: SpotlightInput) => Effect.Effect<SpotlightResult, HostBridgeError>
  readonly copyText: (text: string) => Effect.Effect<boolean>
}

export class ObeliskHost extends Context.Service<ObeliskHost, ObeliskHostImpl>()(
  "obelisk/ObeliskHost"
) {}

export class GetBootstrap extends Query.Service<GetBootstrap>()("obelisk/GetBootstrap", {
  success: SettingsBootstrapSchema,
  error: HostBridgeError,
  staleTime: "Infinity",
  reactivityKeys: () => ["sqlite", "bootstrap"]
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return () => host.getBootstrap()
    })
  )
}

export class GetFacets extends Query.Service<GetFacets>()("obelisk/GetFacets", {
  args: {
    source: Schema.String
  },
  success: FacetsResultSchema,
  error: HostBridgeError,
  staleTime: "Infinity",
  reactivityKeys: () => ["sqlite", "facets"]
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) => host.queryFacets({ source: args.source })
    })
  )
}

export class GetCatalogue extends Query.Service<GetCatalogue>()("obelisk/GetCatalogue", {
  args: {
    query: Schema.String,
    source: Schema.String,
    project: Schema.String,
    quiet: Schema.Boolean,
    limit: Schema.Number,
    offset: Schema.Number
  },
  success: CatalogueResultSchema,
  error: HostBridgeError,
  staleTime: "Infinity",
  reactivityKeys: () => ["sqlite", "catalogue"]
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host.queryCatalogue({
          query: args.query,
          source: args.source,
          project: args.project,
          quiet: args.quiet,
          limit: args.limit,
          offset: args.offset
        })
    })
  )
}

export class GetSessionDetail extends Query.Service<GetSessionDetail>()(
  "obelisk/GetSessionDetail",
  {
    args: {
      sessionId: Schema.String,
      limit: Schema.NullOr(Schema.Number)
    },
    success: AssembledSessionDetailSchema,
    error: HostBridgeError,
    staleTime: "Infinity",
    reactivityKeys: (args) => ["sqlite", "session", `session:${args.sessionId}`]
  }
) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host
          .querySessionRows({ sessionId: args.sessionId, limit: args.limit })
          .pipe(Effect.map(assembleSessionDetail))
    })
  )
}

export class GetSubagentDetail extends Query.Service<GetSubagentDetail>()(
  "obelisk/GetSubagentDetail",
  {
    args: {
      agentId: Schema.String
    },
    success: AssembledSubagentDetailSchema,
    error: HostBridgeError,
    staleTime: "Infinity",
    reactivityKeys: (args) => ["sqlite", "subagent", `subagent:${args.agentId}`]
  }
) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host
          .querySubagentRows({ agentId: args.agentId })
          .pipe(Effect.map(assembleSubagentDetail))
    })
  )
}

export class GetMemories extends Query.Service<GetMemories>()("obelisk/GetMemories", {
  args: {
    query: Schema.String,
    includeArchived: Schema.Boolean,
    limit: Schema.Number
  },
  success: MemoriesResultSchema,
  error: HostBridgeError,
  staleTime: "Infinity",
  reactivityKeys: () => ["sqlite", "memories"]
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host.queryMemories({
          query: args.query,
          includeArchived: args.includeArchived,
          limit: args.limit
        })
    })
  )
}

export class GetMemoryBody extends Query.Service<GetMemoryBody>()("obelisk/GetMemoryBody", {
  args: {
    id: Schema.String
  },
  success: MemoryBodyResultSchema,
  error: HostBridgeError,
  staleTime: "Infinity",
  reactivityKeys: (args) => ["sqlite", "memories", `memory:${args.id}`]
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) => host.readMemoryBody({ id: args.id })
    })
  )
}

export class RunBuild extends Command.Service<RunBuild>()("obelisk/RunBuild", {
  success: BuildResultSchema
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      const reactivity = yield* Reactivity.Reactivity
      return () =>
        host.runBuild().pipe(
          Effect.tap((result) =>
            result.ok ? reactivity.invalidate(["sqlite", "bootstrap"]) : Effect.void
          ),
          Effect.catchTag("HostBridgeError", (err) =>
            Effect.succeed({
              ok: false,
              db: null,
              error: err.message,
              duration_ms: 0
            })
          )
        )
    })
  )
}

export class SetSpotlightExcluded extends Command.Service<SetSpotlightExcluded>()(
  "obelisk/SetSpotlightExcluded",
  {
    args: {
      excluded: Schema.Boolean
    },
    success: SpotlightResultSchema
  }
) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      const reactivity = yield* Reactivity.Reactivity
      return (args) =>
        host.setSpotlightExcluded({ excluded: args.excluded }).pipe(
          Effect.tap(() => reactivity.invalidate(["bootstrap"])),
          Effect.catchTag("HostBridgeError", (err) =>
            Effect.succeed({
              excluded: !args.excluded,
              marker_path: "",
              error: err.message
            })
          )
        )
    })
  )
}

export class RevealPath extends Command.Service<RevealPath>()("obelisk/RevealPath", {
  args: {
    path: Schema.String,
    sessionId: Schema.NullOr(Schema.String)
  },
  success: ActionResultSchema
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host.revealPath({ path: args.path, sessionId: args.sessionId }).pipe(
          Effect.catchTag("HostBridgeError", (err) =>
            Effect.succeed({ ok: false, message: null, error: err.message })
          )
        )
    })
  )
}

export class OpenFileRef extends Command.Service<OpenFileRef>()("obelisk/OpenFileRef", {
  args: {
    path: Schema.String,
    sessionId: Schema.NullOr(Schema.String),
    memoryId: Schema.NullOr(Schema.String),
    line: Schema.NullOr(Schema.Number),
    column: Schema.NullOr(Schema.Number)
  },
  success: ActionResultSchema
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) =>
        host
          .openFileRef({
            path: args.path,
            sessionId: args.sessionId,
            memoryId: args.memoryId,
            line: args.line,
            column: args.column
          })
          .pipe(
            Effect.catchTag("HostBridgeError", (err) =>
              Effect.succeed({ ok: false, message: null, error: err.message })
            )
          )
    })
  )
}

export class CopySnippet extends Command.Service<CopySnippet>()("obelisk/CopySnippet", {
  args: {
    text: Schema.String
  },
  success: Schema.Boolean
}) {
  static readonly layer = this.toLayer(
    Effect.gen(function*() {
      const host = yield* ObeliskHost
      return (args) => host.copyText(args.text)
    })
  )
}

/**
 * Zero-polling live refresh stream backed by `ObeliskHost.waitDatabaseChange`
 * (suspended on macOS `FSEvents` `CheckedContinuation`, 0.0% idle CPU).
 *
 * Whenever the revision advances, invalidates `"sqlite"` and `"bootstrap"` in
 * `Reactivity` so every active `Query.Service` refetches seamlessly.
 */
export const watchDatabaseChanges: Stream.Stream<
  number,
  never,
  ObeliskHost | Reactivity.Reactivity
> = Stream.unwrap(
  Effect.gen(function*() {
    const host = yield* ObeliskHost
    const reactivity = yield* Reactivity.Reactivity
    return Stream.unfold(0, (sinceRevision) =>
      host.waitDatabaseChange({ sinceRevision }).pipe(
        Effect.flatMap((event) => {
          const next = event.revision > sinceRevision ? event.revision : sinceRevision + 1
          return reactivity
            .invalidate(["sqlite", "bootstrap"])
            .pipe(Effect.as([next, next] as const))
        }),
        // If a host does not support live change watching or closes cleanly,
        // terminate the subscription quietly with zero busy-looping.
        Effect.catchTag("HostBridgeError", () => Effect.succeed(undefined))
      )
    )
  })
)

export const ObeliskQueriesAndCommandsLayer = Layer.mergeAll(
  GetBootstrap.layer,
  GetFacets.layer,
  GetCatalogue.layer,
  GetSessionDetail.layer,
  GetSubagentDetail.layer,
  GetMemories.layer,
  GetMemoryBody.layer,
  RunBuild.layer,
  SetSpotlightExcluded.layer,
  RevealPath.layer,
  OpenFileRef.layer,
  CopySnippet.layer
)

export const ObeliskDomainLayer = ObeliskQueriesAndCommandsLayer.pipe(
  Layer.provideMerge(Reactivity.layer)
)
