// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { afterEach, describe, expect, test } from "bun:test"
import * as Effect from "effect/Effect"
import * as Fiber from "effect/Fiber"
import * as Layer from "effect/Layer"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Stream from "effect/Stream"
import * as Subscription from "effect/ui/Subscription"
import * as Locator from "effect/ui/testing/Locator"
import * as TestHost from "effect/ui/testing/TestHost"
import * as UiSchema from "effect/ui/UiSchema"
import {
  GetCatalogue,
  GetFacets,
  ObeliskDomainLayer,
  watchDatabaseChanges
} from "../src/app/services.js"
import { ui } from "../src/app/vocabulary.js"
import {
  createSqliteFixtureHost,
  type SqliteFixtureHost
} from "./helpers/sqlite-fixture-service.js"

describe("Obelisk SQLite catalogue, facets, FTS5, Unicode search, and live Reactivity", () => {
  const activeFixtures: SqliteFixtureHost[] = []

  const makeFixture = (options?: Parameters<typeof createSqliteFixtureHost>[0]) => {
    const fixture = createSqliteFixtureHost(options)
    activeFixtures.push(fixture)
    return fixture
  }

  afterEach(() => {
    while (activeFixtures.length > 0) {
      const fixture = activeFixtures.pop()
      fixture?.close()
    }
  })

  test("orders catalogue by COALESCE(ended_at, started_at) DESC, id DESC with pagination and quiet separation", async () => {
    const fixture = makeFixture()

    // Effective timestamp: 2026-12-01T12:00:00Z (uses ended_at over earlier started_at)
    fixture.seedSession({
      id: "sess-early-start-late-end",
      title: "Late finish session",
      project: "obelisk",
      started_at: "2026-12-01T09:00:00Z",
      ended_at: "2026-12-01T12:00:00Z",
      message_count: 14
    })

    // Effective timestamp: 2026-12-01T11:30:00Z (ended_at is NULL -> falls back to started_at)
    fixture.seedSession({
      id: "sess-no-end",
      title: "In-progress session",
      project: "obelisk",
      started_at: "2026-12-01T11:30:00Z",
      ended_at: null,
      message_count: 5
    })

    // Tie-breakers at exact same timestamp 2026-12-01T11:00:00Z -> id DESC ("sess-tie-z" before "sess-tie-a")
    fixture.seedSession({
      id: "sess-tie-a",
      title: "Tie breaker A",
      project: "obelisk",
      started_at: "2026-12-01T10:00:00Z",
      ended_at: "2026-12-01T11:00:00Z",
      message_count: 3
    })
    fixture.seedSession({
      id: "sess-tie-z",
      title: "Tie breaker Z",
      project: "obelisk",
      started_at: "2026-12-01T10:30:00Z",
      ended_at: "2026-12-01T11:00:00Z",
      message_count: 8
    })

    // Two untitled ("quiet") sessions: one NULL title, one empty string title
    fixture.seedSession({
      id: "quiet-null",
      title: null,
      project: "obelisk",
      started_at: "2026-12-01T13:00:00Z",
      ended_at: "2026-12-01T13:05:00Z",
      message_count: 1
    })
    fixture.seedSession({
      id: "quiet-empty",
      title: "",
      project: "obelisk",
      started_at: "2026-12-01T08:00:00Z",
      ended_at: null,
      message_count: 1
    })

    const page1 = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "all",
        project: "all",
        quiet: false,
        limit: 2,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(page1.sessions.map((s) => s.id)).toEqual([
      "sess-early-start-late-end",
      "sess-no-end"
    ])
    expect(page1.total_count).toBe(4)
    expect(page1.quiet_count).toBe(2)
    expect(page1.has_more).toBe(true)

    const page2 = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "all",
        project: "all",
        quiet: false,
        limit: 2,
        offset: 2
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(page2.sessions.map((s) => s.id)).toEqual(["sess-tie-z", "sess-tie-a"])
    expect(page2.total_count).toBe(4)
    expect(page2.quiet_count).toBe(2)
    expect(page2.has_more).toBe(false)

    const quietPage = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "all",
        project: "all",
        quiet: true,
        limit: 10,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(quietPage.sessions.map((s) => s.id)).toEqual(["quiet-null", "quiet-empty"])
    expect(quietPage.total_count).toBe(2)
    expect(quietPage.quiet_count).toBe(2)
    expect(quietPage.has_more).toBe(false)
  })

  test("filters by source (including NULL -> claude default), project, and aggregates GetFacets", async () => {
    const fixture = makeFixture()

    fixture.seedSession({
      id: "s-claude-explicit",
      title: "Claude refactor",
      project: "obelisk",
      project_path: "/repo/obelisk",
      source: "claude",
      started_at: "2026-12-02T10:00:00Z",
      ended_at: "2026-12-02T10:30:00Z"
    })
    fixture.seedSession({
      id: "s-claude-null",
      title: "Legacy null-source session",
      project: "obelisk",
      project_path: "/repo/obelisk",
      source: null,
      started_at: "2026-12-02T09:00:00Z",
      ended_at: "2026-12-02T09:15:00Z"
    })
    fixture.seedSession({
      id: "s-codex",
      title: "Codex unified patch",
      project: "obelisk",
      project_path: "/repo/obelisk",
      source: "codex",
      started_at: "2026-12-02T11:00:00Z",
      ended_at: "2026-12-02T11:20:00Z"
    })
    fixture.seedSession({
      id: "s-kimi",
      title: "Kimi trace inspection",
      project: "effect-swiftui",
      project_path: "/repo/effect-swiftui",
      source: "kimi",
      started_at: "2026-12-02T12:00:00Z",
      ended_at: "2026-12-02T12:45:00Z"
    })
    fixture.seedSession({
      id: "s-pi",
      title: "Pi terminal run",
      project: "effect-swiftui",
      project_path: "/repo/effect-swiftui",
      source: "pi",
      started_at: "2026-12-02T08:00:00Z",
      ended_at: "2026-12-02T08:10:00Z"
    })
    fixture.seedSession({
      id: "s-codex-quiet",
      title: null,
      project: "obelisk",
      project_path: "/repo/obelisk",
      source: "codex",
      started_at: "2026-12-02T11:50:00Z",
      ended_at: null
    })

    fixture.seedMemory({
      id: "mem-active",
      project: "obelisk",
      summary: "Active memory",
      created_at: "2026-12-02T10:00:00Z"
    })
    fixture.seedMemory({
      id: "mem-archived",
      project: "obelisk",
      summary: "Archived memory",
      created_at: "2026-12-01T10:00:00Z",
      deleted_at: "2026-12-02T11:00:00Z",
      deleted_reason: "superseded"
    })

    const allResult = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "all",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(allResult.sessions.map((s) => s.id)).toEqual([
      "s-kimi",
      "s-codex",
      "s-claude-explicit",
      "s-claude-null",
      "s-pi"
    ])
    // NULL source row is projected as "claude"
    const nullSourceProjected = allResult.sessions.find((s) => s.id === "s-claude-null")
    expect(nullSourceProjected?.source).toBe("claude")

    // Filtering by "claude" includes BOTH explicit "claude" and NULL-source rows
    const claudeOnly = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "claude",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(claudeOnly.sessions.map((s) => s.id)).toEqual([
      "s-claude-explicit",
      "s-claude-null"
    ])

    for (const [provider, expectedId] of [
      ["codex", "s-codex"],
      ["kimi", "s-kimi"],
      ["pi", "s-pi"]
    ] as const) {
      const providerCat = await Effect.runPromise(
        GetCatalogue.get({
          query: "",
          source: provider,
          project: "all",
          quiet: false,
          limit: 20,
          offset: 0
        }).pipe(Effect.provide(fixture.appLayer))
      )
      expect(providerCat.sessions.map((s) => s.id)).toEqual([expectedId])
    }

    // Project filtering
    const swiftUiProject = await Effect.runPromise(
      GetCatalogue.get({
        query: "",
        source: "all",
        project: "effect-swiftui",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(swiftUiProject.sessions.map((s) => s.id)).toEqual(["s-kimi", "s-pi"])

    // GetFacets aggregation
    const allFacets = await Effect.runPromise(
      GetFacets.get({ source: "all" }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(allFacets.sources).toEqual(["claude", "codex", "kimi", "pi"])
    expect(allFacets.total_sessions).toBe(6)
    expect(allFacets.quiet_sessions).toBe(1)
    expect(allFacets.active_memories).toBe(1)
    expect(allFacets.archived_memories).toBe(1)
    expect(allFacets.projects).toEqual([
      {
        project: "effect-swiftui",
        project_path: "/repo/effect-swiftui",
        session_count: 2,
        last_active: "2026-12-02T12:45:00Z"
      },
      {
        project: "obelisk",
        project_path: "/repo/obelisk",
        session_count: 4,
        last_active: "2026-12-02T11:50:00Z"
      }
    ])

    const codexFacets = await Effect.runPromise(
      GetFacets.get({ source: "codex" }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(codexFacets.sources).toEqual(["claude", "codex", "kimi", "pi"])
    expect(codexFacets.total_sessions).toBe(2)
    expect(codexFacets.quiet_sessions).toBe(1)
    expect(codexFacets.projects.map((p) => p.project)).toEqual(["obelisk"])
  })

  test("searches messages_fts with snippets while excluding is_meta=1 and inactive/hidden visibility", async () => {
    const fixture = makeFixture()

    fixture.seedSession({
      id: "s-visible-hit",
      title: "Routine session alpha",
      project: "obelisk",
      started_at: "2026-12-03T10:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-visible-hit",
      session_id: "s-visible-hit",
      role: "assistant",
      text: "Configured SQLITE_PREPARE_PERSISTENT statement cache for zero-churn WAL reads.",
      is_meta: 0,
      visibility: "visible"
    })

    fixture.seedSession({
      id: "s-meta-excluded",
      title: "Routine session beta",
      project: "obelisk",
      started_at: "2026-12-03T11:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-meta",
      session_id: "s-meta-excluded",
      role: "user",
      text: "System injected SQLITE_PREPARE_PERSISTENT inside harness reminder block.",
      is_meta: 1,
      visibility: "visible"
    })

    fixture.seedSession({
      id: "s-inactive-excluded",
      title: "Routine session gamma",
      project: "obelisk",
      started_at: "2026-12-03T12:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-inactive",
      session_id: "s-inactive-excluded",
      role: "assistant",
      text: "Rolled back branch mentioning SQLITE_PREPARE_PERSISTENT.",
      is_meta: 0,
      visibility: "inactive"
    })

    fixture.seedSession({
      id: "s-hidden-excluded",
      title: "Routine session delta",
      project: "obelisk",
      started_at: "2026-12-03T13:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-hidden",
      session_id: "s-hidden-excluded",
      role: "assistant",
      text: "Hidden internal note with SQLITE_PREPARE_PERSISTENT.",
      is_meta: 0,
      visibility: "hidden"
    })

    const ftsHits = await Effect.runPromise(
      GetCatalogue.get({
        query: "SQLITE_PREPARE_PERSISTENT",
        source: "all",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(ftsHits.sessions.map((s) => s.id)).toEqual(["s-visible-hit"])
    expect(ftsHits.sessions[0]?.fts_snippet).toContain("SQLITE_PREPARE_PERSISTENT")
    expect(ftsHits.total_count).toBe(1)
  })

  test("handles malformed FTS5 syntax via buildSafeFtsQuery and matches Unicode titles/branches via catalogue_contains", async () => {
    const fixture = makeFixture()

    fixture.seedSession({
      id: "s-malformed-target",
      title: "Build pipeline diagnostic",
      project: "obelisk",
      git_branch: "main",
      started_at: "2026-12-04T09:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-malformed-1",
      session_id: "s-malformed-target",
      role: "user",
      text: "Investigating fix for codex foo-bar when running --build in CI.",
      is_meta: 0,
      visibility: "visible"
    })

    fixture.seedSession({
      id: "s-boolean-words",
      title: "Boolean keywords discussion",
      project: "obelisk",
      git_branch: "main",
      started_at: "2026-12-04T09:30:00Z"
    })
    fixture.seedMessage({
      uuid: "m-boolean-words",
      session_id: "s-boolean-words",
      role: "assistant",
      text: "SQL expressions combine AND OR NOT clauses carefully.",
      is_meta: 0,
      visibility: "visible"
    })

    fixture.seedSession({
      id: "s-unicode-french",
      title: "École Polytechnique parser notes",
      project: "obelisk",
      git_branch: "feat/école-normale",
      started_at: "2026-12-04T10:00:00Z"
    })
    fixture.seedSession({
      id: "s-unicode-german",
      title: "ÜBER-fast virtualized NSTableView",
      project: "obelisk",
      git_branch: "perf/über-list",
      started_at: "2026-12-04T10:15:00Z"
    })
    fixture.seedSession({
      id: "s-unicode-greek",
      title: " Architecture review",
      project: "obelisk",
      git_branch: "topic/Συνάντηση-notes",
      started_at: "2026-12-04T10:30:00Z"
    })
    fixture.seedSession({
      id: "s-unicode-cjk",
      title: "日本語のトランスクリプト検証",
      project: "obelisk",
      git_branch: "feat/cjk-search",
      started_at: "2026-12-04T10:45:00Z"
    })

    // 1. Malformed FTS5 punctuation / flags / trailing Kleene star after flag
    const punctuationSearch = await Effect.runPromise(
      GetCatalogue.get({
        query: "fix(codex): foo-bar --build*",
        source: "all",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(punctuationSearch.sessions.map((s) => s.id)).toEqual(["s-malformed-target"])

    // 2. Bare FTS5 boolean operators ("AND OR NOT") would throw raw FTS5 syntax error without fallback
    const operatorSearch = await Effect.runPromise(
      GetCatalogue.get({
        query: "AND OR NOT",
        source: "all",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(operatorSearch.sessions.map((s) => s.id)).toEqual(["s-boolean-words"])

    // 3. Pure punctuation query with zero alphanumeric tokens does not crash FTS5
    const purePunctuation = await Effect.runPromise(
      GetCatalogue.get({
        query: "--- *** (( )) :::",
        source: "all",
        project: "all",
        quiet: false,
        limit: 20,
        offset: 0
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(purePunctuation.sessions).toEqual([])

    // 4. Unicode non-ASCII case-insensitive matching via catalogue_contains (beyond ASCII LIKE/LOWER)
    for (const [needle, expectedId] of [
      ["école", "s-unicode-french"],
      ["ÉCOLE", "s-unicode-french"],
      ["über", "s-unicode-german"],
      ["συνάντηση", "s-unicode-greek"],
      ["トランスクリプト", "s-unicode-cjk"]
    ] as const) {
      const unicodeRes = await Effect.runPromise(
        GetCatalogue.get({
          query: needle,
          source: "all",
          project: "all",
          quiet: false,
          limit: 20,
          offset: 0
        }).pipe(Effect.provide(fixture.appLayer))
      )
      expect(unicodeRes.sessions.map((s) => s.id)).toEqual([expectedId])
    }
  })

  test("preserves tool_calls insertion order via ORDER BY tc.rowid instead of alphabetical idx_tc_session_name", async () => {
    const fixture = makeFixture()

    fixture.seedSession({
      id: "s-tools",
      title: "Tool order check",
      project: "obelisk",
      started_at: "2026-12-04T12:00:00Z"
    })
    fixture.seedMessage({
      uuid: "m-tools-1",
      session_id: "s-tools",
      role: "assistant",
      type: "assistant",
      content_type: "tool_use",
      timestamp: "2026-12-04T12:00:01Z"
    })

    // Intentionally reverse-alphabetical tool names so idx_tc_session_name would scramble them without ORDER BY tc.rowid
    fixture.seedToolCall({
      id: "tc-first",
      message_uuid: "m-tools-1",
      session_id: "s-tools",
      name: "ZshExec"
    })
    fixture.seedToolCall({
      id: "tc-second",
      message_uuid: "m-tools-1",
      session_id: "s-tools",
      name: "McpQuery"
    })
    fixture.seedToolCall({
      id: "tc-third",
      message_uuid: "m-tools-1",
      session_id: "s-tools",
      name: "ApplyPatch"
    })

    const rows = await Effect.runPromise(
      fixture.host.querySessionRows({ sessionId: "s-tools", limit: null })
    )
    expect(rows.tool_calls.map((tc) => `${tc.id}:${tc.name}`)).toEqual([
      "tc-first:ZshExec",
      "tc-second:McpQuery",
      "tc-third:ApplyPatch"
    ])
  })

  test("live FSEvents Reactivity refresh: notifyDatabaseChange wakes watchDatabaseChanges and invalidates cached GetCatalogue", async () => {
    const fixture = makeFixture()

    fixture.seedSession({
      id: "s-initial",
      title: "Initial indexed session",
      project: "obelisk",
      started_at: "2026-12-05T10:00:00Z",
      ended_at: "2026-12-05T10:05:00Z"
    })

    const LiveMsg = UiSchema.TaggedEnum({
      DatabaseChanged: { revision: Schema.Number }
    })

    const LiveCatalogueProbe = ui({
      name: "LiveCatalogueProbe",
      model: Schema.Struct({ lastRevision: Schema.Number }),
      message: LiveMsg,
      queries: {
        catalogue: {
          query: GetCatalogue,
          args: () => ({
            query: "",
            source: "all",
            project: "all",
            quiet: false,
            limit: 20,
            offset: 0
          })
        }
      }
    }).make({
      init: () => ({ lastRevision: 0 }),
      update: ($, msg) => $.evolve({ lastRevision: msg.revision }),
      subscriptions: () => [
        Subscription.make(
          "fsevents-watch",
          watchDatabaseChanges.pipe(
            Stream.map((revision) => LiveMsg.DatabaseChanged({ revision }))
          )
        )
      ],
      view: (h, model) =>
        AsyncResult.match(h.queries.catalogue, {
          onInitial: () => h.label.prop("value", "loading"),
          onFailure: () => h.label.prop("value", "error"),
          onSuccess: ({ value }) =>
            h.stack.children(
              h.label
                .prop("accessibilityIdentifier", "revision")
                .prop("value", `rev:${model.lastRevision}`),
              h.list
                .prop("accessibilityIdentifier", "catalogue-list")
                .prop(
                  "rowIDs",
                  value.sessions.map((s) => s.id)
                )
            )
        })
    })

    // Place TestHost.layer() beneath ObeliskDomainLayer + fixture.layer so subscription & query fibers run on TestHost's deterministic scheduler
    const testLayer = ObeliskDomainLayer.pipe(
      Layer.provideMerge(fixture.layer),
      Layer.provideMerge(TestHost.layer())
    )

    await Effect.gen(function* () {
      const root = yield* TestHost.mount(LiveCatalogueProbe, {})
      yield* TestHost.settle

      const byId = (id: string) =>
        Locator.make(`id(${id})`, (node) =>
          Locator.elements(node).filter((el) => el.props?.["accessibilityIdentifier"] === id)
        )
      const propOf = (id: string, key: string): unknown => {
        const found = root.get(byId(id))
        return found._tag === "Element" ? found.props[key] : undefined
      }

      expect(propOf("revision", "value")).toBe("rev:0")
      expect(propOf("catalogue-list", "rowIDs")).toEqual(["s-initial"])

      // Insert a newer session directly into SQLite while staleTime is "Infinity".
      // Before FSEvents notification fires, cached query remains untouched.
      fixture.seedSession({
        id: "s-live-arrived",
        title: "Newly written WAL session",
        project: "obelisk",
        started_at: "2026-12-05T11:00:00Z",
        ended_at: "2026-12-05T11:10:00Z"
      })
      yield* TestHost.settle
      expect(propOf("catalogue-list", "rowIDs")).toEqual(["s-initial"])

      // Trigger deterministic FSEvents notification -> wakes waitDatabaseChange -> Reactivity.invalidate(["sqlite", "bootstrap"])
      const nextRev = fixture.notifyDatabaseChange()
      expect(nextRev).toBe(1)
      yield* TestHost.settle

      expect(propOf("revision", "value")).toBe("rev:1")
      expect(propOf("catalogue-list", "rowIDs")).toEqual([
        "s-live-arrived",
        "s-initial"
      ])
    }).pipe(Effect.scoped, Effect.provide(testLayer), Effect.runPromise)

    // Also verify direct Query.changes stream subscription without a component tree
    await Effect.gen(function* () {
      const seenBatches: Array<ReadonlyArray<string>> = []
      const watcherFiber = yield* Effect.forkScoped(Stream.runDrain(watchDatabaseChanges))
      const queryFiber = yield* Effect.forkScoped(
        GetCatalogue.changes({
          query: "",
          source: "all",
          project: "all",
          quiet: false,
          limit: 20,
          offset: 0
        }).pipe(
          Stream.runForEach((result) =>
            Effect.sync(() => {
              if (AsyncResult.isSuccess(result) && !result.waiting) {
                seenBatches.push(result.value.sessions.map((s) => s.id))
              }
            })
          )
        )
      )

      yield* Effect.yieldNow
      // Allow initial fetch to settle
      for (let i = 0; i < 10 && seenBatches.length < 1; i++) {
        yield* Effect.sleep("5 millis")
      }
      expect(seenBatches[0]).toEqual(["s-live-arrived", "s-initial"])

      fixture.seedSession({
        id: "s-stream-third",
        title: "Third live session",
        project: "obelisk",
        started_at: "2026-12-05T12:00:00Z"
      })
      fixture.notifyDatabaseChange()

      for (let i = 0; i < 20 && seenBatches.length < 2; i++) {
        yield* Effect.sleep("5 millis")
      }
      expect(seenBatches[1]).toEqual(["s-stream-third", "s-live-arrived", "s-initial"])

      yield* Fiber.interrupt(queryFiber)
      yield* Fiber.interrupt(watcherFiber)
    }).pipe(Effect.scoped, Effect.provide(fixture.appLayer), Effect.runPromise)
  })
})
