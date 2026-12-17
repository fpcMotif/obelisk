// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { afterEach, describe, expect, test } from "bun:test"
import * as Effect from "effect/Effect"
import * as Exit from "effect/Exit"
import * as Layer from "effect/Layer"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Schema from "effect/Schema"
import * as Command from "effect/ui/Command"
import * as Locator from "effect/ui/testing/Locator"
import * as TestHost from "effect/ui/testing/TestHost"
import * as UiSchema from "effect/ui/UiSchema"
import * as fs from "node:fs"
import * as path from "node:path"
import {
  GetBootstrap,
  GetCatalogue,
  GetMemories,
  GetMemoryBody,
  ObeliskDomainLayer,
  OpenFileRef,
  RevealPath,
  RunBuild,
  SetSpotlightExcluded
} from "../src/app/services.js"
import { ui } from "../src/app/vocabulary.js"
import {
  createSqliteFixtureHost,
  makeFixtureTempDir,
  removeFixtureTempDir,
  resolveObeliskPaths,
  type SqliteFixtureHost
} from "./helpers/sqlite-fixture-service.js"

describe("Obelisk SQLite memories (sync-ready + stock 11-column), settings, path precedence, and file open safety", () => {
  const activeFixtures: SqliteFixtureHost[] = []
  const tempDirs: string[] = []

  const makeTemp = (prefix?: string): string => {
    const dir = makeFixtureTempDir(prefix)
    tempDirs.push(dir)
    return dir
  }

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
    while (tempDirs.length > 0) {
      const dir = tempDirs.pop()
      if (dir !== undefined) {
        removeFixtureTempDir(dir)
      }
    }
  })

  test("sync-ready memory contract (syncMemoryColumns: true): inline body, updated_at, deleted_at tombstones, and GetMemoryBody inline resolution", async () => {
    const fixture = makeFixture({ syncMemoryColumns: true })

    fixture.seedSession({
      id: "sess-mem-1",
      title: "Stage 1 sync contract design",
      project: "obelisk",
      started_at: "2026-12-01T10:00:00Z"
    })

    // Active memory with explicit inline body and updated_at newer than created_at
    fixture.seedMemory({
      id: "mem-inline-updated",
      session_id: "sess-mem-1",
      project: "obelisk",
      message_start: "m1",
      message_end: "m8",
      path: "/repo/obelisk/.obelisk/memories/sync-contract.md",
      anchors: JSON.stringify([{ path: "src/app/schemas.ts", line: 250 }]),
      summary: "Sync-ready memory record fields",
      created_at: "2026-12-01T10:00:00Z",
      updated_at: "2026-12-05T15:30:00Z",
      body: "# Sync Contract\n\nCarries stable `id`, inline `body`, `updated_at`, and `deleted_at`."
    })

    // Active memory where updated_at is NULL -> COALESCE(updated_at, created_at)
    fixture.seedMemory({
      id: "mem-inline-created-fallback",
      session_id: "sess-mem-1",
      project: "obelisk",
      summary: "Older active memory without explicit updated_at",
      created_at: "2026-12-03T09:00:00Z",
      updated_at: null,
      body: "Older inline body content."
    })

    // Archived tombstone memory (deleted_at IS NOT NULL)
    fixture.seedMemory({
      id: "mem-tombstone",
      session_id: "sess-mem-1",
      project: "obelisk",
      summary: "Superseded prototype notes",
      created_at: "2026-12-02T08:00:00Z",
      updated_at: "2026-12-04T12:00:00Z",
      body: "Archived body kept for tombstone audit.",
      deleted_at: "2026-12-04T12:00:00Z",
      deleted_reason: "superseded by ADR-0007"
    })

    // 1. includeArchived: false hides tombstones while reporting accurate counts
    const activeOnly = await Effect.runPromise(
      GetMemories.get({
        query: "",
        includeArchived: false,
        limit: 50
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(activeOnly.active_count).toBe(2)
    expect(activeOnly.archived_count).toBe(1)
    expect(activeOnly.memories.map((m) => m.id)).toEqual([
      "mem-inline-updated",
      "mem-inline-created-fallback"
    ])
    expect(activeOnly.memories[0]?.body).toContain("Carries stable `id`")
    expect(activeOnly.memories[0]?.updated_at).toBe("2026-12-05T15:30:00Z")
    expect(activeOnly.memories[0]?.session_title).toBe("Stage 1 sync contract design")
    expect(activeOnly.memories[0]?.deleted_at).toBeNull()
    expect(activeOnly.memories[1]?.updated_at).toBe("2026-12-03T09:00:00Z")

    // 2. includeArchived: true includes tombstoned records with deleted_at + deleted_reason
    const withArchived = await Effect.runPromise(
      GetMemories.get({
        query: "",
        includeArchived: true,
        limit: 50
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(withArchived.active_count).toBe(2)
    expect(withArchived.archived_count).toBe(1)
    expect(withArchived.memories.map((m) => m.id)).toEqual([
      "mem-inline-updated",
      "mem-tombstone",
      "mem-inline-created-fallback"
    ])
    const tombstone = withArchived.memories.find((m) => m.id === "mem-tombstone")
    expect(tombstone?.deleted_at).toBe("2026-12-04T12:00:00Z")
    expect(tombstone?.deleted_reason).toBe("superseded by ADR-0007")

    // 3. GetMemoryBody resolves inline body directly with resolved_from: "inline"
    const bodyRes = await Effect.runPromise(
      GetMemoryBody.get({ id: "mem-inline-updated" }).pipe(
        Effect.provide(fixture.appLayer)
      )
    )
    expect(bodyRes).toEqual({
      id: "mem-inline-updated",
      body: "# Sync Contract\n\nCarries stable `id`, inline `body`, `updated_at`, and `deleted_at`.",
      resolved_from: "inline"
    })
  })

  test("stock 11-column Obelisk DB compatibility (syncMemoryColumns: false): PRAGMA table_info fallback, markdown file resolution, and symlink/out-of-root rejection", async () => {
    const projectRoot = makeTemp("obelisk-stock-proj-")
    const outsideDir = makeTemp("obelisk-outside-secret-")
    const memoriesDir = path.join(projectRoot, ".obelisk", "memories")
    fs.mkdirSync(memoriesDir, { recursive: true })

    const validMarkdownPath = path.join(memoriesDir, "wal-notes.md")
    fs.writeFileSync(
      validMarkdownPath,
      "# Read-Only WAL Viewer\n\nNever write `__app_heartbeat__` from the viewer.",
      "utf8"
    )

    const outsideSecretPath = path.join(outsideDir, "secret.md")
    fs.writeFileSync(outsideSecretPath, "TOP SECRET OUTSIDE PROJECT ROOT", "utf8")

    const symlinkEscapePath = path.join(memoriesDir, "escape-link.md")
    fs.symlinkSync(outsideSecretPath, symlinkEscapePath)

    const fixture = makeFixture({ syncMemoryColumns: false })

    // Verify actual SQLite schema has the exact stock 11 columns (no body, no updated_at)
    const tableInfo = fixture.db
      .query<{ name: string }, []>("PRAGMA table_info(memories)")
      .all()
    expect(tableInfo.map((c) => c.name)).toEqual([
      "id",
      "session_id",
      "project",
      "message_start",
      "message_end",
      "path",
      "anchors",
      "summary",
      "created_at",
      "deleted_at",
      "deleted_reason"
    ])

    fixture.seedSession({
      id: "sess-stock-1",
      title: "Stock DB indexing run",
      project: "obelisk",
      project_path: projectRoot,
      started_at: "2026-12-06T09:00:00Z"
    })

    fixture.seedMemory({
      id: "mem-stock-valid",
      session_id: "sess-stock-1",
      project: "obelisk",
      path: validMarkdownPath,
      summary: "Read-only WAL viewer rules",
      created_at: "2026-12-06T09:30:00Z"
    })

    fixture.seedMemory({
      id: "mem-stock-symlink-escape",
      session_id: "sess-stock-1",
      project: "obelisk",
      path: symlinkEscapePath,
      summary: "Malicious symlink inside .obelisk/memories",
      created_at: "2026-12-06T09:31:00Z"
    })

    fixture.seedMemory({
      id: "mem-stock-out-of-root",
      session_id: "sess-stock-1",
      project: "obelisk",
      path: outsideSecretPath,
      summary: "Out-of-root absolute file path",
      created_at: "2026-12-06T09:32:00Z"
    })

    const listed = await Effect.runPromise(
      GetMemories.get({
        query: "",
        includeArchived: false,
        limit: 20
      }).pipe(Effect.provide(fixture.appLayer))
    )

    expect(listed.active_count).toBe(3)
    const validRecord = listed.memories.find((m) => m.id === "mem-stock-valid")
    expect(validRecord?.body).toBeNull()
    expect(validRecord?.updated_at).toBe("2026-12-06T09:30:00Z")

    // Valid in-project file resolves from disk
    const validBody = await Effect.runPromise(
      GetMemoryBody.get({ id: "mem-stock-valid" }).pipe(
        Effect.provide(fixture.appLayer)
      )
    )
    expect(validBody).toEqual({
      id: "mem-stock-valid",
      body: "# Read-Only WAL Viewer\n\nNever write `__app_heartbeat__` from the viewer.",
      resolved_from: "file"
    })

    // Symlink escape inside project pointing outside project root MUST be blocked
    const escapedBody = await Effect.runPromise(
      GetMemoryBody.get({ id: "mem-stock-symlink-escape" }).pipe(
        Effect.provide(fixture.appLayer)
      )
    )
    expect(escapedBody).toEqual({
      id: "mem-stock-symlink-escape",
      body: null,
      resolved_from: "missing"
    })

    // Out-of-root file path MUST be blocked
    const outsideBody = await Effect.runPromise(
      GetMemoryBody.get({ id: "mem-stock-out-of-root" }).pipe(
        Effect.provide(fixture.appLayer)
      )
    )
    expect(outsideBody).toEqual({
      id: "mem-stock-out-of-root",
      body: null,
      resolved_from: "missing"
    })
  })

  test("memories_fts + substring search matches summary tokens, diacritics, and mid-path substrings", async () => {
    const fixture = makeFixture({ syncMemoryColumns: true })

    fixture.seedMemory({
      id: "mem-fts-diacritic",
      project: "obelisk",
      path: "/repo/obelisk/.obelisk/memories/2026-12-parser.md",
      summary: "École Unicode61 FTS5 tokenizer behavior",
      created_at: "2026-12-07T10:00:00Z"
    })

    fixture.seedMemory({
      id: "mem-midpath",
      project: "obelisk",
      path: "/repo/obelisk/.obelisk/memories/2026_stage1_fsevents_bridge_notes.md",
      summary: "Zero-polling database watcher",
      created_at: "2026-12-07T11:00:00Z"
    })

    // Diacritic-stripped multi-token query matched via memories_fts (`unicode61 remove_diacritics 1`)
    const ftsHit = await Effect.runPromise(
      GetMemories.get({
        query: "ecole tokenizer",
        includeArchived: false,
        limit: 20
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(ftsHit.memories.map((m) => m.id)).toEqual(["mem-fts-diacritic"])

    // True mid-token/mid-filename substring (`"events_brid"` inside `2026_stage1_fsevents_bridge_notes.md`, which unicode61 token boundaries alone wouldn't match)
    const substringHit = await Effect.runPromise(
      GetMemories.get({
        query: "events_brid",
        includeArchived: false,
        limit: 20
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(substringHit.memories.map((m) => m.id)).toEqual(["mem-midpath"])

    // Malformed FTS5 operator syntax falls back cleanly via buildSafeFtsQuery without throwing
    const malformedHit = await Effect.runPromise(
      GetMemories.get({
        query: "watcher(zero-polling): --database*",
        includeArchived: false,
        limit: 20
      }).pipe(Effect.provide(fixture.appLayer))
    )
    expect(malformedHit.memories.map((m) => m.id)).toEqual(["mem-midpath"])
  })

  test("settings & storage path precedence: OBELISK_HOME (~ expansion & relative rejection), ~/.obelisk over OBELISK_USE_XDG=1, and XDG layout", async () => {
    const home = makeTemp("obelisk-paths-home-")

    // 1. OBELISK_HOME with `~/` expansion -> layout = "custom"
    const customFixture = makeFixture({
      homeDir: home,
      env: {
        OBELISK_HOME: "~/portable-obelisk",
        OBELISK_USE_XDG: "1"
      }
    })
    const customBoot = await Effect.runPromise(
      GetBootstrap.get({}).pipe(Effect.provide(customFixture.appLayer))
    )
    const expectedCustomDir = path.join(home, "portable-obelisk")
    expect(customBoot.layout).toBe("custom")
    expect(customBoot.data_dir).toBe(expectedCustomDir)
    expect(customBoot.config_dir).toBe(expectedCustomDir)
    expect(customBoot.db_path).toBe(path.join(expectedCustomDir, "obelisk.sqlite"))
    expect(customBoot.settings_path).toBe(path.join(expectedCustomDir, "settings.json"))
    expect(customBoot.writer_lock_path).toBe(
      path.join(expectedCustomDir, "writer.lock.sqlite")
    )

    // Relative OBELISK_HOME must be rejected (both in resolveObeliskPaths and GetBootstrap)
    expect(() =>
      resolveObeliskPaths({
        homeDir: home,
        env: { OBELISK_HOME: "relative/obelisk-dir" }
      })
    ).toThrow("OBELISK_HOME must be an absolute path or begin with ~")

    const invalidHomeFixture = makeFixture({
      homeDir: home,
      env: { OBELISK_HOME: "relative/obelisk-dir" }
    })
    const invalidBootExit = await Effect.runPromiseExit(
      GetBootstrap.get({}).pipe(Effect.provide(invalidHomeFixture.appLayer))
    )
    expect(Exit.isFailure(invalidBootExit)).toBe(true)

    // 2. Opt-in XDG when ~/.obelisk does NOT exist -> layout = "xdg"
    const xdgData = path.join(home, "custom-xdg-data")
    const xdgConfig = path.join(home, "custom-xdg-config")
    const xdgFixture = makeFixture({
      homeDir: home,
      env: {
        OBELISK_USE_XDG: "1",
        XDG_DATA_HOME: xdgData,
        XDG_CONFIG_HOME: xdgConfig
      }
    })
    const xdgBoot = await Effect.runPromise(
      GetBootstrap.get({}).pipe(Effect.provide(xdgFixture.appLayer))
    )
    expect(xdgBoot.layout).toBe("xdg")
    expect(xdgBoot.data_dir).toBe(path.join(xdgData, "obelisk"))
    expect(xdgBoot.config_dir).toBe(path.join(xdgConfig, "obelisk"))

    // Relative or `~`-prefixed XDG vars do NOT expand `~` and fall back to ~/.config/obelisk & ~/.local/share/obelisk
    const xdgFallbackPaths = resolveObeliskPaths({
      homeDir: home,
      env: {
        OBELISK_USE_XDG: "1",
        XDG_CONFIG_HOME: "~/ignored-tilde",
        XDG_DATA_HOME: "relative/ignored"
      }
    })
    expect(xdgFallbackPaths.layout).toBe("xdg")
    expect(xdgFallbackPaths.configDir).toBe(path.join(home, ".config", "obelisk"))
    expect(xdgFallbackPaths.dataDir).toBe(path.join(home, ".local", "share", "obelisk"))

    // 3. Existing ~/.obelisk MUST win over OBELISK_USE_XDG=1 -> layout = "legacy"
    const legacyDir = path.join(home, ".obelisk")
    fs.mkdirSync(legacyDir, { recursive: true })
    fs.writeFileSync(
      path.join(legacyDir, "settings.json"),
      JSON.stringify({ editorScheme: "zed" }),
      "utf8"
    )

    const legacyWinsFixture = makeFixture({
      homeDir: home,
      env: {
        OBELISK_USE_XDG: "1",
        XDG_DATA_HOME: xdgData,
        XDG_CONFIG_HOME: xdgConfig
      }
    })
    const legacyBoot = await Effect.runPromise(
      GetBootstrap.get({}).pipe(Effect.provide(legacyWinsFixture.appLayer))
    )
    expect(legacyBoot.layout).toBe("legacy")
    expect(legacyBoot.data_dir).toBe(legacyDir)
    expect(legacyBoot.config_dir).toBe(legacyDir)
    expect(legacyBoot.editor_scheme).toBe("zed")
    expect(legacyBoot.settings_error).toBeNull()

    // Corrupt settings.json surfaces settings_error (never silently ignored as ENOENT)
    fs.writeFileSync(path.join(legacyDir, "settings.json"), "{ invalid json", "utf8")
    const corruptFixture = makeFixture({ homeDir: home })
    const corruptBoot = await Effect.runPromise(
      GetBootstrap.get({}).pipe(Effect.provide(corruptFixture.appLayer))
    )
    expect(corruptBoot.settings_error).toContain("Invalid settings.json")
  })

  test("SetSpotlightExcluded creates/removes .metadata_never_index and RunBuild triggers Reactivity cache invalidation", async () => {
    let buildCalls = 0
    const fixture = makeFixture({
      dbExists: false,
      onBuild: ({ db, paths }) => {
        buildCalls += 1
        db.query(
          `INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source)
           VALUES (?, ?, ?, ?, ?, ?, ?)`
        ).run(
          "s-built-1",
          "Indexed by obelisk --build",
          "obelisk",
          "2026-12-08T10:00:00Z",
          "2026-12-08T10:05:00Z",
          9,
          "claude"
        )
        return {
          ok: true,
          db: paths.dbPath,
          error: null,
          duration_ms: 12
        }
      }
    })

    const ControlMsg = UiSchema.TaggedEnum({
      ClickToggleSpotlight: { excluded: Schema.Boolean },
      ClickRunBuild: {}
    })

    const SettingsAndBuildProbe = ui({
      name: "SettingsAndBuildProbe",
      model: Schema.Struct({}),
      message: ControlMsg,
      queries: {
        bootstrap: { query: GetBootstrap, args: () => ({}) },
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
      init: () => ({}),
      update: ($, msg) => {
        if (msg._tag === "ClickToggleSpotlight") {
          return $.run(
            SetSpotlightExcluded.make({ excluded: msg.excluded }).pipe(Command.asNoop)
          )
        }
        return $.run(RunBuild.make().pipe(Command.asNoop))
      },
      view: (h) =>
        h.stack.children(
          h.button
            .prop("accessibilityIdentifier", "enable-spotlight")
            .on("press", () => ControlMsg.ClickToggleSpotlight({ excluded: true }))
            .children(h.label.prop("value", "Exclude Spotlight")),
          h.button
            .prop("accessibilityIdentifier", "disable-spotlight")
            .on("press", () => ControlMsg.ClickToggleSpotlight({ excluded: false }))
            .children(h.label.prop("value", "Allow Spotlight")),
          h.button
            .prop("accessibilityIdentifier", "run-build")
            .on("press", () => ControlMsg.ClickRunBuild())
            .children(h.label.prop("value", "Rebuild")),
          AsyncResult.match(h.queries.bootstrap, {
            onInitial: () => h.label.prop("value", "boot-loading"),
            onFailure: () => h.label.prop("value", "boot-error"),
            onSuccess: ({ value }) =>
              h.label
                .prop("accessibilityIdentifier", "boot-state")
                .prop(
                  "value",
                  `db:${String(value.db_exists)}|spot:${String(value.spotlight_excluded)}`
                )
          }),
          AsyncResult.match(h.queries.catalogue, {
            onInitial: () => h.label.prop("value", "cat-loading"),
            onFailure: () => h.label.prop("value", "cat-error"),
            onSuccess: ({ value }) =>
              h.list
                .prop("accessibilityIdentifier", "cat-list")
                .prop(
                  "rowIDs",
                  value.sessions.map((s) => s.id)
                )
          })
        )
    })

    const testLayer = ObeliskDomainLayer.pipe(
      Layer.provideMerge(fixture.layer),
      Layer.provideMerge(TestHost.layer())
    )

    const markerPath = path.join(fixture.resolvePaths().dataDir, ".metadata_never_index")

    await Effect.gen(function* () {
      const root = yield* TestHost.mount(SettingsAndBuildProbe, {})
      yield* TestHost.settle

      const byId = (id: string) =>
        Locator.make(`id(${id})`, (node) =>
          Locator.elements(node).filter((el) => el.props?.["accessibilityIdentifier"] === id)
        )
      const propOf = (id: string, key: string): unknown => {
        const found = root.get(byId(id))
        return found._tag === "Element" ? found.props[key] : undefined
      }

      expect(propOf("boot-state", "value")).toBe("db:false|spot:false")
      expect(propOf("cat-list", "rowIDs")).toEqual([])
      expect(fs.existsSync(markerPath)).toBe(false)

      // 1. Enable Spotlight exclusion -> creates .metadata_never_index and invalidates ["bootstrap"]
      Locator.fire(root.get(byId("enable-spotlight")), "press")
      yield* TestHost.settle
      expect(fs.existsSync(markerPath)).toBe(true)
      expect(propOf("boot-state", "value")).toBe("db:false|spot:true")

      // 2. Disable Spotlight exclusion -> removes .metadata_never_index and invalidates ["bootstrap"]
      Locator.fire(root.get(byId("disable-spotlight")), "press")
      yield* TestHost.settle
      expect(fs.existsSync(markerPath)).toBe(false)
      expect(propOf("boot-state", "value")).toBe("db:false|spot:false")

      // 3. RunBuild -> runs onBuild callback and invalidates ["sqlite", "bootstrap"]
      Locator.fire(root.get(byId("run-build")), "press")
      yield* TestHost.settle
      expect(buildCalls).toBe(1)
      expect(propOf("boot-state", "value")).toBe("db:true|spot:false")
      expect(propOf("cat-list", "rowIDs")).toEqual(["s-built-1"])
    }).pipe(Effect.scoped, Effect.provide(testLayer), Effect.runPromise)
  })

  test("OpenFileRef & RevealPath enforce per-session realpath containment and block symlink escapes, directories, and .app bundles", async () => {
    const home = makeTemp("obelisk-fileref-home-")
    const projectA = makeTemp("obelisk-proj-a-")
    const projectB = makeTemp("obelisk-proj-b-")
    const outsideDir = makeTemp("obelisk-outside-")

    // Configure editorScheme = "cursor"
    const legacyDir = path.join(home, ".obelisk")
    fs.mkdirSync(legacyDir, { recursive: true })
    fs.writeFileSync(
      path.join(legacyDir, "settings.json"),
      JSON.stringify({ editorScheme: "cursor" }),
      "utf8"
    )

    // Valid source file inside projectA
    const srcDir = path.join(projectA, "src")
    fs.mkdirSync(srcDir, { recursive: true })
    const validFile = path.join(srcDir, "index.ts")
    fs.writeFileSync(validFile, "export const ok = true\n", "utf8")

    // Valid file inside projectB (belongs to session B, NOT session A!)
    const projectBFile = path.join(projectB, "other.ts")
    fs.writeFileSync(projectBFile, "export const b = 2\n", "utf8")

    // Outside file + symlink inside projectA escaping to outsideDir
    const outsideFile = path.join(outsideDir, "credentials.txt")
    fs.writeFileSync(outsideFile, "secret-token", "utf8")
    const escapeSymlink = path.join(srcDir, "leak.ts")
    fs.symlinkSync(outsideFile, escapeSymlink)

    // macOS .app bundle directory + executable inside .app bundle + regular file ending in .app
    const appBundleDir = path.join(projectA, "EvilPayload.app")
    const appBundleExecDir = path.join(appBundleDir, "Contents", "MacOS")
    fs.mkdirSync(appBundleExecDir, { recursive: true })
    const appBundleBinary = path.join(appBundleExecDir, "EvilPayload")
    fs.writeFileSync(appBundleBinary, "#!/bin/sh\necho pwned\n", "utf8")
    const fakeAppFile = path.join(projectA, " disguised.app")
    fs.writeFileSync(fakeAppFile, "binary", "utf8")

    const fixture = makeFixture({ homeDir: home })

    fixture.seedSession({
      id: "sess-a",
      title: "Project A session",
      project: "proj-a",
      project_path: projectA,
      started_at: "2026-12-09T10:00:00Z"
    })
    fixture.seedSession({
      id: "sess-b",
      title: "Project B session",
      project: "proj-b",
      project_path: projectB,
      started_at: "2026-12-09T11:00:00Z"
    })

    const ActionOutcomeSchema = Schema.Struct({
      ok: Schema.Boolean,
      message: Schema.NullOr(Schema.String),
      error: Schema.NullOr(Schema.String)
    })

    const FileActionMsg = UiSchema.TaggedEnum({
      IssueOpen: {
        path: Schema.String,
        sessionId: Schema.NullOr(Schema.String),
        memoryId: Schema.NullOr(Schema.String),
        line: Schema.NullOr(Schema.Number),
        column: Schema.NullOr(Schema.Number)
      },
      IssueReveal: {
        path: Schema.String,
        sessionId: Schema.NullOr(Schema.String)
      },
      Completed: {
        result: ActionOutcomeSchema
      }
    })

    const FileActionProbe = ui({
      name: "FileActionProbe",
      model: Schema.Struct({
        lastResult: Schema.NullOr(ActionOutcomeSchema)
      }),
      message: FileActionMsg
    }).make({
      init: () => ({ lastResult: null }),
      update: ($, msg) => {
        if (msg._tag === "IssueOpen") {
          return $.run(
            OpenFileRef.make({
              path: msg.path,
              sessionId: msg.sessionId,
              memoryId: msg.memoryId,
              line: msg.line,
              column: msg.column
            }).pipe(Command.map((result) => FileActionMsg.Completed({ result })))
          )
        }
        if (msg._tag === "IssueReveal") {
          return $.run(
            RevealPath.make({
              path: msg.path,
              sessionId: msg.sessionId
            }).pipe(Command.map((result) => FileActionMsg.Completed({ result })))
          )
        }
        return $.evolve({ lastResult: msg.result })
      },
      view: (h) => h.label.prop("value", "probe")
    })

    const testLayer = ObeliskDomainLayer.pipe(
      Layer.provideMerge(fixture.layer),
      Layer.provideMerge(TestHost.layer())
    )

    await Effect.gen(function* () {
      const root = yield* TestHost.mount(FileActionProbe, {})
      yield* TestHost.settle

      const runOpen = (input: {
        readonly path: string
        readonly sessionId: string | null
        readonly memoryId?: string | null
        readonly line?: number | null
        readonly column?: number | null
      }) =>
        Effect.gen(function* () {
          root.send(
            FileActionMsg.IssueOpen({
              path: input.path,
              sessionId: input.sessionId,
              memoryId: input.memoryId ?? null,
              line: input.line ?? null,
              column: input.column ?? null
            })
          )
          yield* TestHost.settle
          return root.model()!.lastResult!
        })

      // 1. Valid in-root relative path opens via allowlisted cursor:// URL with line & column
      const openedValid = yield* runOpen({
        path: "src/index.ts",
        sessionId: "sess-a",
        line: 42,
        column: 7
      })
      expect(openedValid.ok).toBe(true)
      expect(openedValid.message).toBe(`cursor://file${validFile}:42:7`)
      expect(fixture.openedRefs).toHaveLength(1)
      expect(fixture.openedRefs[0]?.path).toBe(validFile)

      // 2. Symlink escape pointing outside projectA MUST be blocked
      const blockedSymlink = yield* runOpen({
        path: escapeSymlink,
        sessionId: "sess-a"
      })
      expect(blockedSymlink.ok).toBe(false)
      expect(fixture.openedRefs).toHaveLength(1)

      // 3. Cross-session project isolation: sess-a CANNOT open sess-b's file
      const blockedCrossSession = yield* runOpen({
        path: projectBFile,
        sessionId: "sess-a"
      })
      expect(blockedCrossSession.ok).toBe(false)
      expect(fixture.openedRefs).toHaveLength(1)

      // 4. Directory path MUST be blocked (requires stat.isFile())
      const blockedDirectory = yield* runOpen({
        path: srcDir,
        sessionId: "sess-a"
      })
      expect(blockedDirectory.ok).toBe(false)

      // 5. .app bundle directory, binary inside .app bundle, and .app-suffixed file MUST all be blocked
      for (const unsafeAppPath of [appBundleDir, appBundleBinary, fakeAppFile]) {
        const blockedApp = yield* runOpen({
          path: unsafeAppPath,
          sessionId: "sess-a"
        })
        expect(blockedApp.ok).toBe(false)
      }
      expect(fixture.openedRefs).toHaveLength(1)

      // 6. RevealPath blocks symlink escape in session scope while allowing real in-root file
      root.send(FileActionMsg.IssueReveal({ path: escapeSymlink, sessionId: "sess-a" }))
      yield* TestHost.settle
      expect(root.model()?.lastResult?.ok).toBe(false)

      root.send(FileActionMsg.IssueReveal({ path: "src/index.ts", sessionId: "sess-a" }))
      yield* TestHost.settle
      expect(root.model()?.lastResult?.ok).toBe(true)
      expect(fixture.revealedPaths).toEqual([validFile])
    }).pipe(Effect.scoped, Effect.provide(testLayer), Effect.runPromise)
  })

  test("on-disk WAL SQLite database reports live WAL pragmas and validates memoryId-scoped OpenFileRef without writing __app_heartbeat__", async () => {
    const home = makeTemp("obelisk-wal-home-")
    const projectDir = makeTemp("obelisk-wal-proj-")
    const outsideDir = makeTemp("obelisk-wal-outside-")

    const memDir = path.join(projectDir, ".obelisk", "memories")
    const docsDir = path.join(projectDir, "docs")
    fs.mkdirSync(memDir, { recursive: true })
    fs.mkdirSync(docsDir, { recursive: true })

    const memFile = path.join(memDir, "adr-notes.md")
    const linkedDoc = path.join(docsDir, "architecture.md")
    const escapedFile = path.join(outsideDir, "outside.md")
    const symlinkInsideDocs = path.join(docsDir, "escape.md")

    fs.writeFileSync(memFile, "# Memory\nSee [arch](../../docs/architecture.md)\n", "utf8")
    fs.writeFileSync(linkedDoc, "# Architecture\n", "utf8")
    fs.writeFileSync(escapedFile, "# Outside\n", "utf8")
    fs.symlinkSync(escapedFile, symlinkInsideDocs)

    const fixture = makeFixture({
      homeDir: home,
      onDisk: true,
      syncMemoryColumns: false
    })

    fixture.seedSession({
      id: "sess-wal-1",
      title: "WAL pragma check",
      project: "obelisk",
      project_path: projectDir,
      started_at: "2026-12-10T10:00:00Z"
    })
    fixture.seedMemory({
      id: "mem-wal-1",
      session_id: "sess-wal-1",
      project: "obelisk",
      path: memFile,
      summary: "ADR architecture reference",
      created_at: "2026-12-10T10:05:00Z"
    })

    const boot = await Effect.runPromise(
      GetBootstrap.get({}).pipe(Effect.provide(fixture.appLayer))
    )
    expect(boot.db_exists).toBe(true)
    expect(boot.db_size_bytes).toBeGreaterThan(0)
    expect(boot.sqlite_pragmas.journal_mode.toLowerCase()).toBe("wal")
    expect(boot.sqlite_pragmas.busy_timeout).toBe(250)
    expect(boot.sqlite_pragmas.cache_size).toBe(-4096)
    expect(boot.sqlite_pragmas.query_only).toBe(1)

    // Strictly read-only viewer invariant: index_state never carries __app_heartbeat__
    const heartbeat = fixture.db
      .query<{ jsonl_path: string }, []>(
        "SELECT jsonl_path FROM index_state WHERE jsonl_path = '__app_heartbeat__'"
      )
      .get()
    expect(heartbeat).toBeNull()

    // Memory-scoped OpenFileRef resolves relative path from memory file directory inside project root,
    // and rejects relative path traversing into a symlink that escapes project root
    const validMemRef = await Effect.runPromise(
      fixture.host.openFileRef({
        path: "../../docs/architecture.md",
        sessionId: null,
        memoryId: "mem-wal-1",
        line: 10,
        column: null
      })
    )
    expect(validMemRef.ok).toBe(true)
    expect(validMemRef.message).toBe(`vscode://file${linkedDoc}:10`)

    const escapedMemRef = await Effect.runPromise(
      fixture.host.openFileRef({
        path: "../../docs/escape.md",
        sessionId: null,
        memoryId: "mem-wal-1",
        line: null,
        column: null
      })
    )
    expect(escapedMemRef.ok).toBe(false)
    expect(fixture.openedRefs).toHaveLength(1)
  })
})
