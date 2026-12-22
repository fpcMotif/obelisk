// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { Database } from "bun:sqlite"
import * as Effect from "effect/Effect"
import * as Layer from "effect/Layer"
import type * as Reactivity from "effect/reactivity/Reactivity"
import * as Query from "effect/ui/Query"
import * as fs from "node:fs"
import * as os from "node:os"
import * as path from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import type {
  ActionResult,
  BuildResult,
  CatalogueInput,
  CatalogueResult,
  DatabaseChangeResult,
  EditorScheme,
  FacetsInput,
  FacetsResult,
  MemoriesInput,
  MemoriesResult,
  MemoryBodyInput,
  MemoryBodyResult,
  MemoryRecord,
  MessageRow,
  OpenFileRefInput,
  ProjectFacet,
  RevealPathInput,
  SessionRowsInput,
  SessionRowsResult,
  SessionSummary,
  SettingsBootstrap,
  SpotlightInput,
  SpotlightResult,
  StorageLayout,
  SubagentRow,
  SubagentRowsInput,
  SubagentRowsResult,
  SummaryRow,
  ToolCallRow,
  ToolResultRow,
  WaitDatabaseChangeInput,
  WorkflowAgentRow,
  WorkflowRow
} from "../../src/app/schemas.js"
import {
  CopySnippet,
  GetBootstrap,
  GetCatalogue,
  GetFacets,
  GetMemories,
  GetMemoryBody,
  GetSessionDetail,
  GetSubagentDetail,
  HostBridgeError,
  ObeliskDomainLayer,
  ObeliskHost,
  type ObeliskHostImpl,
  OpenFileRef,
  RevealPath,
  RunBuild,
  SetSpotlightExcluded
} from "../../src/app/services.js"

const SCHEMA_SQL_PATH = fileURLToPath(
  new URL("../../../../packages/core/src/schema.sql", import.meta.url)
)

const ALLOWED_EDITOR_SCHEMES: ReadonlySet<EditorScheme> = new Set<EditorScheme>([
  "vscode",
  "vscode-insiders",
  "cursor",
  "windsurf",
  "zed"
])

const DEFAULT_EDITOR_SCHEME: EditorScheme = "vscode"

export interface ResolvedObeliskPaths {
  readonly layout: StorageLayout
  readonly configDir: string
  readonly dataDir: string
  readonly settingsPath: string
  readonly dbPath: string
  readonly writerLockPath: string
  readonly recapDir: string
  readonly legacyDir: string
  readonly legacyDbPath: string
}

export interface ResolveObeliskPathsOptions {
  readonly env?: Readonly<Record<string, string | undefined>> | undefined
  readonly homeDir?: string | undefined
  readonly pathExists?: ((targetPath: string) => boolean) | undefined
}

function expandTilde(value: string, homeDir: string): string {
  if (value === "~") return homeDir
  if (value.startsWith("~/") || value.startsWith("~\\")) {
    return path.join(homeDir, value.slice(2))
  }
  return value
}

function absoluteEnvPath(
  value: unknown,
  homeDir: string,
  name: string,
  expandHome = false
): string | null {
  if (typeof value !== "string" || value.trim().length === 0) return null
  const expanded = expandHome ? expandTilde(value, homeDir) : value
  if (!path.isAbsolute(expanded)) {
    if (name === "OBELISK_HOME") {
      throw new Error("OBELISK_HOME must be an absolute path or begin with ~")
    }
    return null
  }
  return path.resolve(expanded)
}

/**
 * Exact replica of `packages/core/src/paths.ts` `resolveObeliskPaths`:
 * 1) `OBELISK_HOME` (`layout = "custom"`, `~` expansion, throws if relative)
 * 2) Existing `~/.obelisk` (`layout = "legacy"`, wins over `OBELISK_USE_XDG=1`)
 * 3) `OBELISK_USE_XDG === "1"` (`layout = "xdg"`, `XDG_CONFIG_HOME` / `XDG_DATA_HOME`)
 * 4) Default `~/.obelisk` (`layout = "legacy"`)
 */
export function resolveObeliskPaths(
  options: ResolveObeliskPathsOptions = {}
): ResolvedObeliskPaths {
  const env = options.env ?? process.env
  const home = path.resolve(options.homeDir ?? os.homedir())
  const pathExists = options.pathExists ?? fs.existsSync
  const legacyDir = path.join(home, ".obelisk")
  const legacyDbPath = path.join(home, ".claude", "obelisk.sqlite")
  const configuredHome = absoluteEnvPath(env["OBELISK_HOME"], home, "OBELISK_HOME", true)

  let layout: StorageLayout
  let configDir: string
  let dataDir: string

  if (configuredHome !== null) {
    layout = "custom"
    configDir = configuredHome
    dataDir = configuredHome
  } else if (pathExists(legacyDir)) {
    layout = "legacy"
    configDir = legacyDir
    dataDir = legacyDir
  } else if (env["OBELISK_USE_XDG"] === "1") {
    layout = "xdg"
    configDir = path.join(
      absoluteEnvPath(env["XDG_CONFIG_HOME"], home, "XDG_CONFIG_HOME") ??
        path.join(home, ".config"),
      "obelisk"
    )
    dataDir = path.join(
      absoluteEnvPath(env["XDG_DATA_HOME"], home, "XDG_DATA_HOME") ??
        path.join(home, ".local", "share"),
      "obelisk"
    )
  } else {
    layout = "legacy"
    configDir = legacyDir
    dataDir = legacyDir
  }

  return {
    layout,
    configDir,
    dataDir,
    settingsPath: path.join(configDir, "settings.json"),
    dbPath: path.join(dataDir, "obelisk.sqlite"),
    writerLockPath: path.join(dataDir, "writer.lock.sqlite"),
    recapDir: path.join(dataDir, "recap"),
    legacyDir,
    legacyDbPath
  }
}

export function makeFixtureTempDir(prefix = "obelisk-effectui-test-"): string {
  const raw = fs.mkdtempSync(path.join(os.tmpdir(), prefix))
  return fs.realpathSync(raw)
}

export function removeFixtureTempDir(dirPath: string): void {
  try {
    const target = fs.existsSync(dirPath) ? fs.realpathSync(dirPath) : dirPath
    fs.rmSync(target, { recursive: true, force: true })
  } catch {
    // Best-effort cleanup when directory was already removed.
  }
}

/**
 * Safe FTS5 fallback tokenizer matching `packages/core/src/query.ts:379-385`.
 */
export function buildSafeFtsQuery(text: unknown, separator = " "): string {
  const tokens = String(text ?? "").match(/[\p{Letter}\p{Number}]+/gu) ?? []
  return tokens
    .slice(0, 12)
    .map((token) => `"${token}"`)
    .join(separator)
}

/**
 * Deterministic Unicode case-insensitive literal substring matcher matching
 * `app/src/main/index.ts:220-223` `catalogue_contains` UDF.
 */
export function catalogueContains(
  title: string | null,
  project: string | null,
  gitBranch: string | null,
  needle: string
): boolean {
  const trimmed = needle.trim()
  if (trimmed.length === 0) return true
  const q = trimmed.toLowerCase()
  const matches = (candidate: string | null) =>
    typeof candidate === "string" && candidate.toLowerCase().includes(q)
  return matches(title) || matches(project) || matches(gitBranch)
}

export function buildEditorUrl(options: {
  readonly scheme?: string | null | undefined
  readonly filePath: string
  readonly line?: number | null | undefined
  readonly column?: number | null | undefined
}): string {
  const rawScheme = String(options.scheme ?? "")
  const resolved: EditorScheme = ALLOWED_EDITOR_SCHEMES.has(rawScheme as EditorScheme)
    ? (rawScheme as EditorScheme)
    : DEFAULT_EDITOR_SCHEME
  const fileUrl = pathToFileURL(options.filePath, {
    windows: !path.posix.isAbsolute(options.filePath)
  })
  const networkRoot = fileUrl.host ? `//${fileUrl.host}` : ""
  let target = `${resolved}://file${networkRoot}${fileUrl.pathname}`
  const lineNumber = Number(options.line)
  if (Number.isInteger(lineNumber) && lineNumber > 0) {
    target += `:${lineNumber}`
    const columnNumber = Number(options.column)
    if (Number.isInteger(columnNumber) && columnNumber > 0) {
      target += `:${columnNumber}`
    }
  }
  return target
}

interface MemoriesTableColumns {
  readonly exists: boolean
  readonly hasBody: boolean
  readonly hasUpdatedAt: boolean
}

function hasTable(db: Database, tableName: string): boolean {
  const row = db
    .query<{ ok: number }, [string]>(
      "SELECT 1 AS ok FROM sqlite_master WHERE type IN ('table', 'view') AND name = ? LIMIT 1"
    )
    .get(tableName)
  return row !== null
}

function inspectMemoriesColumns(db: Database): MemoriesTableColumns {
  if (!hasTable(db, "memories")) {
    return { exists: false, hasBody: false, hasUpdatedAt: false }
  }
  const cols = db.query<{ name: string }, []>("PRAGMA table_info(memories)").all()
  const names = new Set(cols.map((col) => col.name))
  return {
    exists: true,
    hasBody: names.has("body"),
    hasUpdatedAt: names.has("updated_at")
  }
}

function readSettingsFile(settingsPath: string): {
  readonly editorScheme: EditorScheme
  readonly settingsError: string | null
} {
  let rawText: string
  try {
    rawText = fs.readFileSync(settingsPath, "utf8")
  } catch (err) {
    const code = (err as NodeJS.ErrnoException | undefined)?.code
    if (code === "ENOENT") {
      return { editorScheme: DEFAULT_EDITOR_SCHEME, settingsError: null }
    }
    return {
      editorScheme: DEFAULT_EDITOR_SCHEME,
      settingsError: err instanceof Error ? err.message : String(err)
    }
  }

  let parsed: unknown
  try {
    parsed = JSON.parse(rawText)
  } catch (err) {
    return {
      editorScheme: DEFAULT_EDITOR_SCHEME,
      settingsError: `Invalid settings.json: ${err instanceof Error ? err.message : String(err)}`
    }
  }

  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return {
      editorScheme: DEFAULT_EDITOR_SCHEME,
      settingsError: "settings.json root must be a JSON object"
    }
  }

  const record = parsed as Record<string, unknown>
  if (
    record["providerRoots"] !== undefined &&
    (typeof record["providerRoots"] !== "object" ||
      record["providerRoots"] === null ||
      Array.isArray(record["providerRoots"]))
  ) {
    return {
      editorScheme: DEFAULT_EDITOR_SCHEME,
      settingsError: "settings.json providerRoots must be an object"
    }
  }

  const rawScheme = record["editorScheme"]
  const editorScheme: EditorScheme =
    typeof rawScheme === "string" && ALLOWED_EDITOR_SCHEMES.has(rawScheme as EditorScheme)
      ? (rawScheme as EditorScheme)
      : DEFAULT_EDITOR_SCHEME

  return { editorScheme, settingsError: null }
}

function normalizeLexicalRoots(roots: ReadonlyArray<string | null | undefined>): string[] {
  const seen = new Set<string>()
  for (const root of roots) {
    if (typeof root !== "string" || root.trim().length === 0 || !path.isAbsolute(root)) {
      continue
    }
    seen.add(path.resolve(root))
  }
  return [...seen]
}

function resolveRealRoots(lexicalRoots: ReadonlyArray<string>): string[] {
  const seen = new Set<string>()
  for (const root of lexicalRoots) {
    try {
      seen.add(fs.realpathSync(root))
    } catch {
      // Skip non-existent project root on disk.
    }
  }
  return [...seen]
}

function isWithinRoots(candidate: string, roots: ReadonlyArray<string>): boolean {
  return roots.some((root) => candidate === root || candidate.startsWith(root + path.sep))
}

function isBundleLikePath(targetPath: string): boolean {
  const segments = targetPath.split(path.sep)
  return segments.some((segment) => segment.toLowerCase().endsWith(".app"))
}

function findConventionalMemoryProjectRoot(memoryFilePath: string): string | null {
  let directory = path.dirname(path.resolve(memoryFilePath))
  while (true) {
    if (
      path.basename(directory) === "memories" &&
      path.basename(path.dirname(directory)) === ".obelisk"
    ) {
      return path.dirname(path.dirname(directory))
    }
    const parent = path.dirname(directory)
    if (parent === directory) return null
    directory = parent
  }
}

function isIndexedSessionProjectRoot(
  db: Database,
  lexicalRoot: string,
  realRoot: string | null
): boolean {
  const direct = db
    .query<{ ok: number }, [string, string]>(
      "SELECT 1 AS ok FROM sessions WHERE project_path = ? OR project_path = ? LIMIT 1"
    )
    .get(lexicalRoot, realRoot ?? lexicalRoot)
  if (direct !== null) return true

  if (realRoot === null) return false
  const rows = db
    .query<{ project_path: string | null }, []>(
      "SELECT DISTINCT project_path FROM sessions WHERE project_path IS NOT NULL AND project_path != ''"
    )
    .all()
  for (const row of rows) {
    if (!row.project_path || !path.isAbsolute(row.project_path)) continue
    try {
      const candidateReal = fs.realpathSync(row.project_path)
      if (candidateReal === realRoot) return true
    } catch {
      // Ignore stale indexed project_path that no longer exists on disk.
    }
  }
  return false
}

function collectMemoryAllowedRoots(
  db: Database,
  memory: {
    readonly path: string | null
    readonly project: string | null
    readonly session_id: string | null
  }
): { readonly lexicalRoots: string[]; readonly realRoots: string[] } {
  const lexicalCandidates: string[] = []

  if (typeof memory.path === "string" && path.isAbsolute(memory.path)) {
    const conventional = findConventionalMemoryProjectRoot(memory.path)
    if (conventional !== null) {
      let realConventional: string | null = null
      try {
        realConventional = fs.realpathSync(conventional)
      } catch {
        // Conventional root does not exist on disk.
      }
      if (isIndexedSessionProjectRoot(db, conventional, realConventional)) {
        lexicalCandidates.push(conventional)
      }
    }
  }

  if (typeof memory.session_id === "string" && memory.session_id.length > 0) {
    const session = db
      .query<{ project: string | null; project_path: string | null }, [string]>(
        "SELECT project, project_path FROM sessions WHERE id = ?"
      )
      .get(memory.session_id)
    if (
      session &&
      typeof session.project_path === "string" &&
      path.isAbsolute(session.project_path) &&
      !(memory.project && session.project && memory.project !== session.project)
    ) {
      lexicalCandidates.push(session.project_path)
    }
  }

  if (typeof memory.project === "string" && memory.project.length > 0) {
    const rows = db
      .query<{ project_path: string | null }, [string]>(
        "SELECT DISTINCT project_path FROM sessions WHERE project = ? AND project_path IS NOT NULL AND project_path != ''"
      )
      .all(memory.project)
    for (const row of rows) {
      if (row.project_path) lexicalCandidates.push(row.project_path)
    }
  }

  const lexicalRoots = normalizeLexicalRoots(lexicalCandidates)
  const realRoots = resolveRealRoots(lexicalRoots)
  return { lexicalRoots, realRoots }
}

function querySessionRoots(db: Database, sessionId: string): {
  readonly lexicalRoots: string[]
  readonly realRoots: string[]
} {
  const candidates: Array<string | null> = []
  const cwdRows = db
    .query<{ cwd: string }, [string]>(
      `SELECT DISTINCT cwd FROM messages
       WHERE session_id = ? AND cwd IS NOT NULL AND cwd != ''
         AND COALESCE(visibility, 'visible') = 'visible'`
    )
    .all(sessionId)
  for (const row of cwdRows) candidates.push(row.cwd)

  const session = db
    .query<{ project_path: string | null }, [string]>(
      "SELECT project_path FROM sessions WHERE id = ?"
    )
    .get(sessionId)
  if (session?.project_path) candidates.push(session.project_path)

  const lexicalRoots = normalizeLexicalRoots(candidates)
  const realRoots = resolveRealRoots(lexicalRoots)
  return { lexicalRoots, realRoots }
}

function resolveSafeRegularFileInRoots(
  rawPath: string,
  lexicalRoots: ReadonlyArray<string>,
  realRoots: ReadonlyArray<string>,
  extraBaseDir?: string | null
): string | null {
  const cleaned = rawPath.trim()
  if (cleaned.length === 0 || lexicalRoots.length === 0 || realRoots.length === 0) {
    return null
  }

  const candidates: string[] = []
  if (path.isAbsolute(cleaned)) {
    candidates.push(path.resolve(cleaned))
  }
  if (typeof extraBaseDir === "string" && path.isAbsolute(extraBaseDir)) {
    if (!cleaned.includes("\\") && !cleaned.includes(":") && !path.isAbsolute(cleaned)) {
      candidates.push(path.resolve(extraBaseDir, cleaned))
    }
  }
  for (const base of lexicalRoots) {
    candidates.push(path.resolve(base, `.${path.sep}${cleaned}`))
  }

  const uniqueCandidates = [...new Set(candidates)]
  for (const candidate of uniqueCandidates) {
    if (!isWithinRoots(candidate, lexicalRoots)) continue
    if (isBundleLikePath(candidate)) continue
    try {
      const real = fs.realpathSync(candidate)
      if (!isWithinRoots(real, realRoots)) continue
      if (isBundleLikePath(real)) continue
      if (fs.statSync(real).isFile()) return real
    } catch {
      // Candidate does not exist or cannot be resolved; continue searching.
    }
  }
  return null
}

function sourceFilterSql(
  source: string,
  column = "source"
): { readonly clause: string; readonly params: string[] } {
  if (source === "all") return { clause: "", params: [] }
  if (source.length > 0) {
    return { clause: `COALESCE(${column}, 'claude') = ?`, params: [source] }
  }
  return { clause: `COALESCE(${column}, 'claude') = 'claude'`, params: [] }
}

function withReadOnlyQuery<A>(db: Database, execute: () => A): A {
  db.run("PRAGMA query_only = ON;")
  try {
    return execute()
  } finally {
    db.run("PRAGMA query_only = OFF;")
  }
}

export interface SeedSessionInput {
  readonly id: string
  readonly title?: string | null | undefined
  readonly project?: string | null | undefined
  readonly project_path?: string | null | undefined
  readonly started_at?: string | null | undefined
  readonly ended_at?: string | null | undefined
  readonly git_branch?: string | null | undefined
  readonly version?: string | null | undefined
  readonly message_count?: number | null | undefined
  readonly jsonl_path?: string | null | undefined
  readonly source?: string | null | undefined
  readonly started_by?: string | null | undefined
}

export interface SeedMessageInput {
  readonly uuid: string
  readonly session_id: string
  readonly type?: string | null | undefined
  readonly parent_uuid?: string | null | undefined
  readonly timestamp?: string | null | undefined
  readonly role?: string | null | undefined
  readonly text?: string | null | undefined
  readonly content_type?: string | null | undefined
  readonly is_meta?: number | null | undefined
  readonly visibility?: string | null | undefined
  readonly model?: string | null | undefined
  readonly is_sidechain?: number | null | undefined
  readonly agent_id?: string | null | undefined
  readonly input_tokens?: number | null | undefined
  readonly output_tokens?: number | null | undefined
  readonly cwd?: string | null | undefined
  readonly skill?: string | null | undefined
  readonly turn_duration_ms?: number | null | undefined
  readonly source?: string | null | undefined
  readonly harness_kind?: string | null | undefined
}

export interface SeedToolCallInput {
  readonly id: string
  readonly message_uuid: string
  readonly session_id: string
  readonly name?: string | null | undefined
  readonly presentation?: string | null | undefined
  readonly input_json?: string | null | undefined
  readonly file_path?: string | null | undefined
}

export interface SeedToolResultInput {
  readonly tool_use_id: string
  readonly message_uuid: string
  readonly session_id: string
  readonly content?: string | null | undefined
  readonly file_path?: string | null | undefined
  readonly is_error?: number | null | undefined
}

export interface SeedSubagentInput {
  readonly agent_id: string
  readonly session_id: string
  readonly parent_tool_use_id?: string | null | undefined
  readonly agent_type?: string | null | undefined
  readonly description?: string | null | undefined
  readonly duration_ms?: number | null | undefined
  readonly total_tokens?: number | null | undefined
}

export interface SeedWorkflowInput {
  readonly run_id: string
  readonly session_id: string
  readonly parent_tool_use_id?: string | null | undefined
  readonly task_id?: string | null | undefined
  readonly script?: string | null | undefined
  readonly result_json?: string | null | undefined
  readonly timestamp?: string | null | undefined
  readonly agent_count?: number | null | undefined
  readonly duration_ms?: number | null | undefined
  readonly total_tokens?: number | null | undefined
  readonly status?: string | null | undefined
  readonly workflow_name?: string | null | undefined
}

export interface SeedWorkflowAgentInput {
  readonly agent_id: string
  readonly run_id: string
  readonly session_id: string
  readonly agent_type?: string | null | undefined
  readonly description?: string | null | undefined
  readonly phase?: string | null | undefined
  readonly label?: string | null | undefined
  readonly model?: string | null | undefined
  readonly state?: string | null | undefined
  readonly duration_ms?: number | null | undefined
  readonly tokens?: number | null | undefined
  readonly tool_calls?: number | null | undefined
}

export interface SeedSummaryInput {
  readonly id: string
  readonly session_id: string
  readonly timestamp?: string | null | undefined
  readonly source?: string | null | undefined
  readonly content?: string | null | undefined
  readonly visibility?: string | null | undefined
  readonly input_tokens?: number | null | undefined
  readonly output_tokens?: number | null | undefined
}

export interface SeedMemoryInput {
  readonly id: string
  readonly session_id?: string | null | undefined
  readonly project?: string | null | undefined
  readonly message_start?: string | null | undefined
  readonly message_end?: string | null | undefined
  readonly path?: string | null | undefined
  readonly anchors?: string | null | undefined
  readonly summary?: string | null | undefined
  readonly created_at?: string | null | undefined
  readonly updated_at?: string | null | undefined
  readonly body?: string | null | undefined
  readonly deleted_at?: string | null | undefined
  readonly deleted_reason?: string | null | undefined
}

export interface OpenedFileRefRecord {
  readonly path: string
  readonly url: string
  readonly sessionId: string | null
  readonly memoryId: string | null
  readonly line: number | null
  readonly column: number | null
}

export interface CreateSqliteFixtureOptions {
  /**
   * When `true` (default), adds Stage 1 sync-ready `body` and `updated_at`
   * columns onto `memories`. When `false`, keeps the exact stock 11-column
   * `memories` table from `packages/core/src/schema.sql`.
   */
  readonly syncMemoryColumns?: boolean | undefined
  /**
   * Optional environment dictionary used by `resolveObeliskPaths` for
   * `OBELISK_HOME`, `OBELISK_USE_XDG`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`.
   */
  readonly env?: Readonly<Record<string, string | undefined>> | undefined
  /**
   * Optional `HOME` directory for `resolveObeliskPaths`. If omitted, an
   * isolated realpath temp directory is created and removed automatically on `close()`.
   */
  readonly homeDir?: string | undefined
  /**
   * When `true`, creates the SQLite database file on disk in WAL mode at the
   * resolved `dbPath` instead of `:memory:`.
   */
  readonly onDisk?: boolean | undefined
  /**
   * Simulates missing DB onboarding state (`db_exists: false`) when using `:memory:`.
   */
  readonly dbExists?: boolean | undefined
  /**
   * Optional hook invoked when `RunBuild` (`obelisk --build`) runs.
   */
  readonly onBuild?:
    | ((context: {
        readonly db: Database
        readonly paths: ResolvedObeliskPaths
      }) => BuildResult | void)
    | undefined
}

export type FixtureAppServices =
  | ObeliskHost
  | Reactivity.Reactivity
  | Query.Cache
  | GetBootstrap
  | GetFacets
  | GetCatalogue
  | GetSessionDetail
  | GetSubagentDetail
  | GetMemories
  | GetMemoryBody
  | RunBuild
  | SetSpotlightExcluded
  | RevealPath
  | OpenFileRef
  | CopySnippet

export interface SqliteFixtureHost {
  readonly db: Database
  readonly host: ObeliskHostImpl
  readonly layer: Layer.Layer<ObeliskHost>
  readonly appLayer: Layer.Layer<FixtureAppServices>
  readonly homeDir: string
  readonly resolvePaths: () => ResolvedObeliskPaths
  readonly seedSession: (input: SeedSessionInput) => void
  readonly seedMessage: (input: SeedMessageInput) => void
  readonly seedToolCall: (input: SeedToolCallInput) => void
  readonly seedToolResult: (input: SeedToolResultInput) => void
  readonly seedSubagent: (input: SeedSubagentInput) => void
  readonly seedWorkflow: (input: SeedWorkflowInput) => void
  readonly seedWorkflowAgent: (input: SeedWorkflowAgentInput) => void
  readonly seedSummary: (input: SeedSummaryInput) => void
  readonly seedMemory: (input: SeedMemoryInput) => void
  readonly notifyDatabaseChange: () => number
  readonly revealedPaths: string[]
  readonly openedRefs: OpenedFileRefRecord[]
  readonly copiedTexts: string[]
  readonly close: () => void
}

interface DatabaseChangeWaiter {
  readonly sinceRevision: number
  readonly resume: (effect: Effect.Effect<DatabaseChangeResult, HostBridgeError>) => void
}

function searchMessagesFtsSnippets(
  db: Database,
  rawQuery: string
): Map<string, string> {
  const matches = new Map<string, string>()
  if (!hasTable(db, "messages_fts")) return matches

  const sql = `
    SELECT mf.session_id AS session_id,
           snippet(messages_fts, 2, '', '', '…', 18) AS snippet,
           mf.rank AS rank
    FROM messages_fts mf
    JOIN messages m ON m.uuid = mf.uuid
    WHERE mf.text MATCH ?
      AND COALESCE(m.is_meta, 0) = 0
      AND COALESCE(m.visibility, 'visible') = 'visible'
    ORDER BY mf.rank ASC
  `
  const runMatch = (matchExpr: string) =>
    db
      .query<{ session_id: string | null; snippet: string | null }, [string]>(sql)
      .all(matchExpr)

  let rows: Array<{ session_id: string | null; snippet: string | null }>
  try {
    rows = runMatch(rawQuery)
  } catch {
    // Malformed raw FTS5 syntax (operators, punctuation, unbalanced quotes): retry with safe quoted tokens.
    const safe = buildSafeFtsQuery(rawQuery)
    if (safe.length === 0) return matches
    rows = runMatch(safe)
  }

  for (const row of rows) {
    if (typeof row.session_id === "string" && !matches.has(row.session_id)) {
      matches.set(row.session_id, row.snippet ?? "")
    }
  }
  return matches
}

function searchMemoriesFtsRanks(
  db: Database,
  rawQuery: string
): Map<string, number> {
  const ranks = new Map<string, number>()
  if (!hasTable(db, "memories_fts")) return ranks

  const sql = `
    SELECT m.id AS id, mf.rank AS rank
    FROM memories_fts mf
    JOIN memories m ON m.rowid = mf.rowid
    WHERE memories_fts MATCH ?
    ORDER BY mf.rank ASC
  `
  const runMatch = (matchExpr: string) =>
    db.query<{ id: string; rank: number }, [string]>(sql).all(matchExpr)

  let rows: Array<{ id: string; rank: number }>
  try {
    rows = runMatch(rawQuery)
  } catch {
    // Malformed raw FTS5 query: retry with quoted Unicode alphanumeric tokens.
    const safe = buildSafeFtsQuery(rawQuery)
    if (safe.length === 0) return ranks
    rows = runMatch(safe)
  }

  for (const row of rows) {
    if (!ranks.has(row.id)) {
      ranks.set(row.id, row.rank)
    }
  }
  return ranks
}

export function createSqliteFixtureHost(
  options: CreateSqliteFixtureOptions = {}
): SqliteFixtureHost {
  const ownsHomeDir = options.homeDir === undefined
  const homeDir = ownsHomeDir
    ? makeFixtureTempDir("obelisk-effectui-home-")
    : fs.existsSync(options.homeDir!)
      ? fs.realpathSync(options.homeDir!)
      : path.resolve(options.homeDir!)

  const env: Readonly<Record<string, string | undefined>> = options.env ?? {}
  const resolvePaths = () => resolveObeliskPaths({ env, homeDir })

  const syncMemoryColumns = options.syncMemoryColumns ?? true
  const onDisk = options.onDisk ?? false

  let dbFilename = ":memory:"
  if (onDisk) {
    const initialPaths = resolvePaths()
    fs.mkdirSync(initialPaths.dataDir, { recursive: true })
    dbFilename = initialPaths.dbPath
  }

  const db = new Database(dbFilename)
  if (onDisk) {
    db.run("PRAGMA journal_mode = WAL;")
  }
  db.run("PRAGMA busy_timeout = 250;")
  db.run("PRAGMA cache_size = -4096;")
  db.run("PRAGMA mmap_size = 67108864;")
  db.run("PRAGMA temp_store = MEMORY;")

  // Register deterministic `catalogue_contains` UDF when supported by the runtime SQLite binding.
  const maybeRegisterUdf = (
    db as unknown as {
      function?: (
        name: string,
        opts: { deterministic: boolean },
        fn: (t: unknown, p: unknown, b: unknown, q: unknown) => number
      ) => void
    }
  ).function
  if (typeof maybeRegisterUdf === "function") {
    maybeRegisterUdf.call(
      db,
      "catalogue_contains",
      { deterministic: true },
      (title, project, branch, needle) =>
        catalogueContains(
          typeof title === "string" ? title : null,
          typeof project === "string" ? project : null,
          typeof branch === "string" ? branch : null,
          typeof needle === "string" ? needle : ""
        )
          ? 1
          : 0
    )
  }

  // Execute Obelisk's real core schema verbatim.
  const schemaSql = fs.readFileSync(SCHEMA_SQL_PATH, "utf8")
  db.run(schemaSql)

  if (syncMemoryColumns) {
    db.run("ALTER TABLE memories ADD COLUMN body TEXT;")
    db.run("ALTER TABLE memories ADD COLUMN updated_at TEXT;")
  }

  let simulatedDbExists = options.dbExists ?? true
  let currentRevision = 0
  let isClosed = false
  const waiters = new Set<DatabaseChangeWaiter>()

  const revealedPaths: string[] = []
  const openedRefs: OpenedFileRefRecord[] = []
  const copiedTexts: string[] = []

  const notifyDatabaseChange = (): number => {
    currentRevision += 1
    const snapshot = [...waiters]
    for (const waiter of snapshot) {
      if (waiter.sinceRevision < currentRevision) {
        waiters.delete(waiter)
        waiter.resume(Effect.succeed({ revision: currentRevision }))
      }
    }
    return currentRevision
  }

  const seedSession = (input: SeedSessionInput): void => {
    const source = input.source === undefined ? "claude" : input.source
    db.query(
      `INSERT OR REPLACE INTO sessions (
        id, title, project, project_path, started_at, ended_at,
        git_branch, version, message_count, jsonl_path, source, started_by
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.id,
      input.title === undefined ? null : input.title,
      input.project ?? null,
      input.project_path ?? null,
      input.started_at ?? null,
      input.ended_at ?? null,
      input.git_branch ?? null,
      input.version ?? null,
      input.message_count ?? 0,
      input.jsonl_path ?? null,
      source,
      input.started_by ?? null
    )
  }

  const seedMessage = (input: SeedMessageInput): void => {
    const source = input.source === undefined ? "claude" : input.source
    const visibility = input.visibility === undefined ? "visible" : input.visibility
    db.query(
      `INSERT OR REPLACE INTO messages (
        uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
        is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
        cwd, skill, turn_duration_ms, source, harness_kind
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.uuid,
      input.session_id,
      input.type ?? input.role ?? "user",
      input.parent_uuid ?? null,
      input.timestamp ?? null,
      input.role ?? input.type ?? "user",
      input.text ?? null,
      input.content_type ?? "text",
      input.is_meta ?? 0,
      visibility,
      input.model ?? null,
      input.is_sidechain ?? 0,
      input.agent_id ?? null,
      input.input_tokens ?? null,
      input.output_tokens ?? null,
      input.cwd ?? null,
      input.skill ?? null,
      input.turn_duration_ms ?? null,
      source,
      input.harness_kind ?? null
    )
  }

  const seedToolCall = (input: SeedToolCallInput): void => {
    db.query(
      `INSERT OR REPLACE INTO tool_calls (
        id, message_uuid, session_id, name, presentation, input_json, file_path
      ) VALUES (?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.id,
      input.message_uuid,
      input.session_id,
      input.name ?? "Tool",
      input.presentation ?? "default",
      input.input_json ?? "{}",
      input.file_path ?? null
    )
  }

  const seedToolResult = (input: SeedToolResultInput): void => {
    db.query(
      `INSERT OR REPLACE INTO tool_results (
        tool_use_id, message_uuid, session_id, content, file_path, is_error
      ) VALUES (?, ?, ?, ?, ?, ?)`
    ).run(
      input.tool_use_id,
      input.message_uuid,
      input.session_id,
      input.content ?? null,
      input.file_path ?? null,
      input.is_error ?? 0
    )
  }

  const seedSubagent = (input: SeedSubagentInput): void => {
    db.query(
      `INSERT OR REPLACE INTO subagents (
        agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
      ) VALUES (?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.agent_id,
      input.session_id,
      input.parent_tool_use_id ?? null,
      input.agent_type ?? "subagent",
      input.description ?? null,
      input.duration_ms ?? null,
      input.total_tokens ?? null
    )
  }

  const seedWorkflow = (input: SeedWorkflowInput): void => {
    db.query(
      `INSERT OR REPLACE INTO workflows (
        run_id, session_id, parent_tool_use_id, task_id, script, result_json,
        timestamp, agent_count, duration_ms, total_tokens, status, workflow_name
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.run_id,
      input.session_id,
      input.parent_tool_use_id ?? null,
      input.task_id ?? null,
      input.script ?? null,
      input.result_json ?? null,
      input.timestamp ?? null,
      input.agent_count ?? 0,
      input.duration_ms ?? null,
      input.total_tokens ?? null,
      input.status ?? "completed",
      input.workflow_name ?? null
    )
  }

  const seedWorkflowAgent = (input: SeedWorkflowAgentInput): void => {
    db.query(
      `INSERT OR REPLACE INTO workflow_agents (
        agent_id, run_id, session_id, agent_type, description,
        phase, label, model, state, duration_ms, tokens, tool_calls
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.agent_id,
      input.run_id,
      input.session_id,
      input.agent_type ?? null,
      input.description ?? null,
      input.phase ?? null,
      input.label ?? null,
      input.model ?? null,
      input.state ?? null,
      input.duration_ms ?? null,
      input.tokens ?? null,
      input.tool_calls ?? null
    )
  }

  const seedSummary = (input: SeedSummaryInput): void => {
    db.query(
      `INSERT OR REPLACE INTO summaries (
        id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`
    ).run(
      input.id,
      input.session_id,
      input.timestamp ?? null,
      input.source ?? null,
      input.content ?? null,
      input.visibility ?? "visible",
      input.input_tokens ?? null,
      input.output_tokens ?? null
    )
  }

  const seedMemory = (input: SeedMemoryInput): void => {
    const cols = inspectMemoriesColumns(db)
    if (cols.hasBody && cols.hasUpdatedAt) {
      db.query(
        `INSERT OR REPLACE INTO memories (
          id, session_id, project, message_start, message_end,
          path, anchors, summary, created_at, updated_at, body,
          deleted_at, deleted_reason
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
      ).run(
        input.id,
        input.session_id ?? null,
        input.project ?? null,
        input.message_start ?? null,
        input.message_end ?? null,
        input.path ?? null,
        input.anchors ?? null,
        input.summary ?? null,
        input.created_at ?? null,
        input.updated_at ?? null,
        input.body ?? null,
        input.deleted_at ?? null,
        input.deleted_reason ?? null
      )
    } else {
      db.query(
        `INSERT OR REPLACE INTO memories (
          id, session_id, project, message_start, message_end,
          path, anchors, summary, created_at, deleted_at, deleted_reason
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
      ).run(
        input.id,
        input.session_id ?? null,
        input.project ?? null,
        input.message_start ?? null,
        input.message_end ?? null,
        input.path ?? null,
        input.anchors ?? null,
        input.summary ?? null,
        input.created_at ?? null,
        input.deleted_at ?? null,
        input.deleted_reason ?? null
      )
    }
  }

  const host: ObeliskHostImpl = {
    getBootstrap: () =>
      Effect.try({
        try: (): SettingsBootstrap => {
          const paths = resolvePaths()
          const { editorScheme, settingsError } = readSettingsFile(paths.settingsPath)
          const markerPath = path.join(paths.dataDir, ".metadata_never_index")
          const spotlightExcluded = fs.existsSync(markerPath)

          const diskExists = onDisk ? fs.existsSync(paths.dbPath) : simulatedDbExists
          let dbSizeBytes = 0
          let walSizeBytes = 0
          if (onDisk && diskExists) {
            dbSizeBytes = fs.statSync(paths.dbPath).size
            const walPath = `${paths.dbPath}-wal`
            if (fs.existsSync(walPath)) {
              walSizeBytes = fs.statSync(walPath).size
            }
          } else if (diskExists) {
            const pageCount =
              db.query<{ page_count: number }, []>("PRAGMA page_count").get()?.page_count ?? 0
            const pageSize =
              db.query<{ page_size: number }, []>("PRAGMA page_size").get()?.page_size ?? 4096
            dbSizeBytes = pageCount * pageSize
          }

          const pragmas = withReadOnlyQuery(db, () => {
            const journalMode =
              db.query<{ journal_mode: string }, []>("PRAGMA journal_mode").get()?.journal_mode ??
              "memory"
            const busyTimeout =
              db.query<{ timeout: number }, []>("PRAGMA busy_timeout").get()?.timeout ?? 250
            const cacheSize =
              db.query<{ cache_size: number }, []>("PRAGMA cache_size").get()?.cache_size ?? -4096
            const mmapSize =
              db.query<{ mmap_size: number }, []>("PRAGMA mmap_size").get()?.mmap_size ?? 0
            const queryOnly =
              db.query<{ query_only: number }, []>("PRAGMA query_only").get()?.query_only ?? 1
            return {
              journal_mode: journalMode,
              busy_timeout: busyTimeout,
              cache_size: cacheSize,
              mmap_size: mmapSize,
              query_only: queryOnly
            }
          })

          return {
            layout: paths.layout,
            data_dir: paths.dataDir,
            config_dir: paths.configDir,
            db_path: paths.dbPath,
            db_exists: diskExists,
            db_size_bytes: dbSizeBytes,
            wal_size_bytes: walSizeBytes,
            settings_path: paths.settingsPath,
            writer_lock_path: paths.writerLockPath,
            spotlight_excluded: spotlightExcluded,
            editor_scheme: editorScheme,
            sqlite_pragmas: pragmas,
            settings_error: settingsError
          }
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    queryCatalogue: (input: CatalogueInput) =>
      Effect.try({
        try: (): CatalogueResult => {
          if (!simulatedDbExists && !onDisk) {
            return { sessions: [], total_count: 0, quiet_count: 0, has_more: false }
          }
          return withReadOnlyQuery(db, () => {
            const limit = Math.max(1, Math.min(200, Math.trunc(input.limit || 60)))
            const offset = Math.max(0, Math.trunc(input.offset || 0))
            const trimmedQuery = input.query.trim()

            const baseClauses: string[] = []
            const baseParams: Array<string | number> = []

            const srcFilter = sourceFilterSql(input.source)
            if (srcFilter.clause.length > 0) {
              baseClauses.push(srcFilter.clause)
              baseParams.push(...srcFilter.params)
            }
            if (input.project.length > 0 && input.project !== "all") {
              baseClauses.push("project = ?")
              baseParams.push(input.project)
            }

            type RawSessionRow = {
              id: string
              title: string | null
              project: string | null
              project_path: string | null
              started_at: string | null
              ended_at: string | null
              git_branch: string | null
              version: string | null
              message_count: number | null
              jsonl_path: string | null
              source: string
            }

            if (trimmedQuery.length === 0) {
              const quietClause = "(title IS NULL OR title = '')"
              const activeQuietClause = input.quiet
                ? quietClause
                : "(title IS NOT NULL AND title != '')"

              const quietWhere =
                baseClauses.length > 0
                  ? `WHERE ${[...baseClauses, quietClause].join(" AND ")}`
                  : `WHERE ${quietClause}`
              const activeWhere =
                baseClauses.length > 0
                  ? `WHERE ${[...baseClauses, activeQuietClause].join(" AND ")}`
                  : `WHERE ${activeQuietClause}`

              const quietCount =
                db
                  .query<{ count: number }, Array<string | number>>(
                    `SELECT COUNT(*) AS count FROM sessions ${quietWhere}`
                  )
                  .get(...baseParams)?.count ?? 0

              const totalCount =
                db
                  .query<{ count: number }, Array<string | number>>(
                    `SELECT COUNT(*) AS count FROM sessions ${activeWhere}`
                  )
                  .get(...baseParams)?.count ?? 0

              const rows = db
                .query<RawSessionRow, Array<string | number>>(
                  `SELECT id, title, project, project_path, started_at, ended_at,
                          git_branch, version, COALESCE(message_count, 0) AS message_count,
                          jsonl_path, COALESCE(source, 'claude') AS source
                   FROM sessions
                   ${activeWhere}
                   ORDER BY COALESCE(ended_at, started_at) DESC, id DESC
                   LIMIT ? OFFSET ?`
                )
                .all(...baseParams, limit, offset)

              const sessions: SessionSummary[] = rows.map((row) => ({
                id: row.id,
                title: row.title,
                project: row.project,
                project_path: row.project_path,
                started_at: row.started_at,
                ended_at: row.ended_at,
                git_branch: row.git_branch,
                version: row.version,
                message_count: row.message_count ?? 0,
                jsonl_path: row.jsonl_path,
                source: row.source,
                fts_snippet: null
              }))

              return {
                sessions,
                total_count: totalCount,
                quiet_count: quietCount,
                has_more: offset + sessions.length < totalCount
              }
            }

            const ftsSnippets = searchMessagesFtsSnippets(db, trimmedQuery)
            const baseWhere =
              baseClauses.length > 0 ? `WHERE ${baseClauses.join(" AND ")}` : ""
            const candidates = db
              .query<RawSessionRow, Array<string | number>>(
                `SELECT id, title, project, project_path, started_at, ended_at,
                        git_branch, version, COALESCE(message_count, 0) AS message_count,
                        jsonl_path, COALESCE(source, 'claude') AS source
                 FROM sessions
                 ${baseWhere}
                 ORDER BY COALESCE(ended_at, started_at) DESC, id DESC`
              )
              .all(...baseParams)

            const matchedQuiet: SessionSummary[] = []
            const matchedTitled: SessionSummary[] = []

            for (const row of candidates) {
              const metaHit = catalogueContains(
                row.title,
                row.project,
                row.git_branch,
                trimmedQuery
              )
              const ftsSnippet = ftsSnippets.get(row.id) ?? null
              if (!metaHit && ftsSnippet === null) continue

              const summary: SessionSummary = {
                id: row.id,
                title: row.title,
                project: row.project,
                project_path: row.project_path,
                started_at: row.started_at,
                ended_at: row.ended_at,
                git_branch: row.git_branch,
                version: row.version,
                message_count: row.message_count ?? 0,
                jsonl_path: row.jsonl_path,
                source: row.source,
                fts_snippet: ftsSnippet
              }

              const isQuiet = row.title === null || row.title.length === 0
              if (isQuiet) {
                matchedQuiet.push(summary)
              } else {
                matchedTitled.push(summary)
              }
            }

            const activePool = input.quiet ? matchedQuiet : matchedTitled
            const page = activePool.slice(offset, offset + limit)

            return {
              sessions: page,
              total_count: activePool.length,
              quiet_count: matchedQuiet.length,
              has_more: offset + page.length < activePool.length
            }
          })
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    queryFacets: (input: FacetsInput) =>
      Effect.try({
        try: (): FacetsResult => {
          if (!simulatedDbExists && !onDisk) {
            return {
              sources: [],
              projects: [],
              total_sessions: 0,
              quiet_sessions: 0,
              active_memories: 0,
              archived_memories: 0
            }
          }
          return withReadOnlyQuery(db, () => {
            const sourceRows = db
              .query<{ source: string }, []>(
                "SELECT DISTINCT COALESCE(source, 'claude') AS source FROM sessions ORDER BY source ASC"
              )
              .all()
            const sources = sourceRows.map((row) => row.source)

            const srcFilter = sourceFilterSql(input.source)
            const whereAll = srcFilter.clause.length > 0 ? `WHERE ${srcFilter.clause}` : ""
            const whereQuiet =
              srcFilter.clause.length > 0
                ? `WHERE (title IS NULL OR title = '') AND ${srcFilter.clause}`
                : "WHERE (title IS NULL OR title = '')"
            const whereProjects =
              srcFilter.clause.length > 0
                ? `WHERE project IS NOT NULL AND project != '' AND ${srcFilter.clause}`
                : "WHERE project IS NOT NULL AND project != ''"

            const totalSessions =
              db
                .query<{ c: number }, string[]>(`SELECT COUNT(*) AS c FROM sessions ${whereAll}`)
                .get(...srcFilter.params)?.c ?? 0

            const quietSessions =
              db
                .query<{ c: number }, string[]>(
                  `SELECT COUNT(*) AS c FROM sessions ${whereQuiet}`
                )
                .get(...srcFilter.params)?.c ?? 0

            const projects = db
              .query<ProjectFacet, string[]>(
                `SELECT project,
                        MAX(project_path) AS project_path,
                        COUNT(*) AS session_count,
                        MAX(COALESCE(ended_at, started_at)) AS last_active
                 FROM sessions
                 ${whereProjects}
                 GROUP BY project
                 ORDER BY last_active DESC, project ASC`
              )
              .all(...srcFilter.params)

            let activeMemories = 0
            let archivedMemories = 0
            if (hasTable(db, "memories")) {
              activeMemories =
                db
                  .query<{ c: number }, []>(
                    "SELECT COUNT(*) AS c FROM memories WHERE deleted_at IS NULL"
                  )
                  .get()?.c ?? 0
              archivedMemories =
                db
                  .query<{ c: number }, []>(
                    "SELECT COUNT(*) AS c FROM memories WHERE deleted_at IS NOT NULL"
                  )
                  .get()?.c ?? 0
            }

            return {
              sources,
              projects,
              total_sessions: totalSessions,
              quiet_sessions: quietSessions,
              active_memories: activeMemories,
              archived_memories: archivedMemories
            }
          })
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    querySessionRows: (input: SessionRowsInput) =>
      Effect.try({
        try: (): SessionRowsResult =>
          withReadOnlyQuery(db, () => {
            const rawSession = db
              .query<
                {
                  id: string
                  title: string | null
                  project: string | null
                  project_path: string | null
                  started_at: string | null
                  ended_at: string | null
                  git_branch: string | null
                  version: string | null
                  message_count: number | null
                  jsonl_path: string | null
                  source: string
                },
                [string]
              >(
                `SELECT id, title, project, project_path, started_at, ended_at,
                        git_branch, version, COALESCE(message_count, 0) AS message_count,
                        jsonl_path, COALESCE(source, 'claude') AS source
                 FROM sessions WHERE id = ?`
              )
              .get(input.sessionId)

            const session: SessionSummary | null = rawSession
              ? {
                  ...rawSession,
                  message_count: rawSession.message_count ?? 0,
                  fts_snippet: null
                }
              : null

            const totalVisibleMessages =
              db
                .query<{ c: number }, [string]>(
                  `SELECT COUNT(*) AS c
                   FROM messages m
                   WHERE m.session_id = ?
                     AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                     AND COALESCE(m.visibility, 'visible') = 'visible'`
                )
                .get(input.sessionId)?.c ?? 0

            const hasLimit = input.limit !== null && input.limit > 0
            const messagesSql = `
              SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                     m.content_type, m.is_meta, m.visibility, m.model, m.is_sidechain, m.agent_id,
                     m.input_tokens, m.output_tokens, m.cwd, m.skill, m.turn_duration_ms,
                     m.source, m.harness_kind
              FROM messages m
              WHERE m.session_id = ?
                AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                AND COALESCE(m.visibility, 'visible') = 'visible'
              ORDER BY m.timestamp ASC, m.uuid ASC
              ${hasLimit ? "LIMIT ?" : ""}
            `
            const messages = hasLimit
              ? db
                  .query<MessageRow, [string, number]>(messagesSql)
                  .all(input.sessionId, Math.trunc(input.limit!))
              : db.query<MessageRow, [string]>(messagesSql).all(input.sessionId)

            const toolCalls = db
              .query<ToolCallRow, [string, string]>(
                `SELECT tc.id, tc.message_uuid, tc.session_id, tc.name,
                        tc.presentation, tc.input_json, tc.file_path
                 FROM messages m
                 CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
                 WHERE m.session_id = ?
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                   AND tc.session_id = ?
                 ORDER BY tc.rowid ASC`
              )
              .all(input.sessionId, input.sessionId)

            const toolResults = db
              .query<ToolResultRow, [string, string]>(
                `SELECT tr.tool_use_id, tr.message_uuid, tr.session_id,
                        tr.content, tr.file_path, tr.is_error
                 FROM messages m
                 CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
                 WHERE m.session_id = ?
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                   AND tr.session_id = ?
                 ORDER BY tr.rowid ASC`
              )
              .all(input.sessionId, input.sessionId)

            const subagents = db
              .query<SubagentRow, [string]>(
                `SELECT agent_id, session_id, parent_tool_use_id, agent_type,
                        description, duration_ms, total_tokens
                 FROM subagents
                 WHERE session_id = ?
                 ORDER BY rowid ASC`
              )
              .all(input.sessionId)

            const workflows = db
              .query<WorkflowRow, [string]>(
                `SELECT run_id, session_id, parent_tool_use_id, task_id, script,
                        result_json, timestamp, agent_count, duration_ms, total_tokens,
                        status, workflow_name
                 FROM workflows
                 WHERE session_id = ?
                 ORDER BY rowid ASC`
              )
              .all(input.sessionId)

            const workflowAgents = db
              .query<WorkflowAgentRow, [string, string]>(
                `SELECT agent_id, run_id, session_id, agent_type, description,
                        phase, label, model, state, duration_ms, tokens, tool_calls
                 FROM workflow_agents
                 WHERE session_id = ?
                    OR run_id IN (SELECT run_id FROM workflows WHERE session_id = ?)
                 ORDER BY rowid ASC`
              )
              .all(input.sessionId, input.sessionId)

            const summaries = hasTable(db, "summaries")
              ? db
                  .query<SummaryRow, [string]>(
                    `SELECT id, session_id, timestamp, source, content,
                            visibility, input_tokens, output_tokens
                     FROM summaries
                     WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible'
                     ORDER BY timestamp ASC, id ASC`
                  )
                  .all(input.sessionId)
              : []

            return {
              session,
              messages,
              tool_calls: toolCalls,
              tool_results: toolResults,
              subagents,
              workflows,
              workflow_agents: workflowAgents,
              summaries,
              total_visible_messages: totalVisibleMessages,
              truncated: totalVisibleMessages > messages.length
            }
          }),
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    querySubagentRows: (input: SubagentRowsInput) =>
      Effect.try({
        try: (): SubagentRowsResult =>
          withReadOnlyQuery(db, () => {
            const messages = db
              .query<MessageRow, [string]>(
                `SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                        m.content_type, m.is_meta, m.visibility, m.model, m.is_sidechain, m.agent_id,
                        m.input_tokens, m.output_tokens, m.cwd, m.skill, m.turn_duration_ms,
                        m.source, m.harness_kind
                 FROM messages m
                 WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY m.timestamp ASC, m.uuid ASC`
              )
              .all(input.agentId)

            const toolCalls = db
              .query<ToolCallRow, [string]>(
                `SELECT tc.id, tc.message_uuid, tc.session_id, tc.name,
                        tc.presentation, tc.input_json, tc.file_path
                 FROM tool_calls tc
                 JOIN messages m ON m.uuid = tc.message_uuid
                 WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY tc.rowid ASC`
              )
              .all(input.agentId)

            const toolResults = db
              .query<ToolResultRow, [string]>(
                `SELECT tr.tool_use_id, tr.message_uuid, tr.session_id,
                        tr.content, tr.file_path, tr.is_error
                 FROM tool_results tr
                 JOIN messages m ON m.uuid = tr.message_uuid
                 WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY tr.rowid ASC`
              )
              .all(input.agentId)

            return {
              agent_id: input.agentId,
              messages,
              tool_calls: toolCalls,
              tool_results: toolResults
            }
          }),
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    queryMemories: (input: MemoriesInput) =>
      Effect.try({
        try: (): MemoriesResult =>
          withReadOnlyQuery(db, () => {
            const cols = inspectMemoriesColumns(db)
            if (!cols.exists) {
              return { memories: [], active_count: 0, archived_count: 0 }
            }

            const limit = Math.max(1, Math.min(500, Math.trunc(input.limit || 100)))
            const activeCount =
              db
                .query<{ c: number }, []>(
                  "SELECT COUNT(*) AS c FROM memories WHERE deleted_at IS NULL"
                )
                .get()?.c ?? 0
            const archivedCount =
              db
                .query<{ c: number }, []>(
                  "SELECT COUNT(*) AS c FROM memories WHERE deleted_at IS NOT NULL"
                )
                .get()?.c ?? 0

            const bodyExpr = cols.hasBody ? "m.body" : "NULL"
            const updatedAtExpr = cols.hasUpdatedAt
              ? "COALESCE(m.updated_at, m.created_at)"
              : "m.created_at"
            const archivedWhere = input.includeArchived ? "" : "WHERE m.deleted_at IS NULL"
            const trimmedQuery = input.query.trim()

            if (trimmedQuery.length === 0) {
              const memories = db
                .query<MemoryRecord, [number]>(
                  `SELECT m.id,
                          ${bodyExpr} AS body,
                          ${updatedAtExpr} AS updated_at,
                          m.deleted_at,
                          m.deleted_reason,
                          m.session_id,
                          s.title AS session_title,
                          m.project,
                          m.message_start,
                          m.message_end,
                          m.path,
                          m.anchors,
                          m.summary,
                          m.created_at
                   FROM memories m
                   LEFT JOIN sessions s ON s.id = m.session_id
                   ${archivedWhere}
                   ORDER BY COALESCE(${updatedAtExpr}, '') DESC, m.id DESC
                   LIMIT ?`
                )
                .all(limit)

              return {
                memories,
                active_count: activeCount,
                archived_count: archivedCount
              }
            }

            const ftsRanks = searchMemoriesFtsRanks(db, trimmedQuery)
            const qLower = trimmedQuery.toLowerCase()
            const candidates = db
              .query<MemoryRecord, []>(
                `SELECT m.id,
                        ${bodyExpr} AS body,
                        ${updatedAtExpr} AS updated_at,
                        m.deleted_at,
                        m.deleted_reason,
                        m.session_id,
                        s.title AS session_title,
                        m.project,
                        m.message_start,
                        m.message_end,
                        m.path,
                        m.anchors,
                        m.summary,
                        m.created_at
                 FROM memories m
                 LEFT JOIN sessions s ON s.id = m.session_id
                 ${archivedWhere}
                 ORDER BY COALESCE(${updatedAtExpr}, '') DESC, m.id DESC`
              )
              .all()

            const matched = candidates.filter((row) => {
              if (ftsRanks.has(row.id)) return true
              const inSummary =
                typeof row.summary === "string" && row.summary.toLowerCase().includes(qLower)
              const inPath =
                typeof row.path === "string" && row.path.toLowerCase().includes(qLower)
              const inBody =
                typeof row.body === "string" && row.body.toLowerCase().includes(qLower)
              return inSummary || inPath || inBody
            })

            matched.sort((a, b) => {
              const rankA = ftsRanks.get(a.id)
              const rankB = ftsRanks.get(b.id)
              if (rankA !== undefined && rankB !== undefined && rankA !== rankB) {
                return rankA - rankB
              }
              if (rankA !== undefined && rankB === undefined) return -1
              if (rankA === undefined && rankB !== undefined) return 1
              const tsA = a.updated_at ?? a.created_at ?? ""
              const tsB = b.updated_at ?? b.created_at ?? ""
              if (tsA !== tsB) return tsB.localeCompare(tsA)
              return b.id.localeCompare(a.id)
            })

            return {
              memories: matched.slice(0, limit),
              active_count: activeCount,
              archived_count: archivedCount
            }
          }),
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    readMemoryBody: (input: MemoryBodyInput) =>
      Effect.try({
        try: (): MemoryBodyResult =>
          withReadOnlyQuery(db, () => {
            const cols = inspectMemoriesColumns(db)
            if (!cols.exists) {
              return { id: input.id, body: null, resolved_from: "missing" }
            }

            const bodyExpr = cols.hasBody ? "body" : "NULL"
            const row = db
              .query<
                {
                  id: string
                  body: string | null
                  path: string | null
                  project: string | null
                  session_id: string | null
                },
                [string]
              >(
                `SELECT id, ${bodyExpr} AS body, path, project, session_id
                 FROM memories
                 WHERE id = ?`
              )
              .get(input.id)

            if (row === null) {
              return { id: input.id, body: null, resolved_from: "missing" }
            }

            if (typeof row.body === "string") {
              return { id: row.id, body: row.body, resolved_from: "inline" }
            }

            if (typeof row.path !== "string" || !path.isAbsolute(row.path)) {
              return { id: row.id, body: null, resolved_from: "missing" }
            }

            const { lexicalRoots, realRoots } = collectMemoryAllowedRoots(db, row)
            const resolvedFile = resolveSafeRegularFileInRoots(
              row.path,
              lexicalRoots,
              realRoots
            )
            if (resolvedFile === null) {
              return { id: row.id, body: null, resolved_from: "missing" }
            }

            try {
              const content = fs.readFileSync(resolvedFile, "utf8")
              return { id: row.id, body: content, resolved_from: "file" }
            } catch {
              // File disappeared or is unreadable.
              return { id: row.id, body: null, resolved_from: "missing" }
            }
          }),
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    waitDatabaseChange: (input: WaitDatabaseChangeInput) =>
      Effect.callback<DatabaseChangeResult, HostBridgeError>((resume) => {
        if (isClosed) {
          resume(
            Effect.fail(new HostBridgeError({ message: "Database change watcher closed" }))
          )
          return
        }
        if (currentRevision > input.sinceRevision) {
          resume(Effect.succeed({ revision: currentRevision }))
          return
        }
        const waiter: DatabaseChangeWaiter = {
          sinceRevision: input.sinceRevision,
          resume
        }
        waiters.add(waiter)
        return Effect.sync(() => {
          waiters.delete(waiter)
        })
      }),

    revealPath: (input: RevealPathInput) =>
      Effect.try({
        try: (): ActionResult => {
          const paths = resolvePaths()
          const rawTarget = input.path.trim()
          if (rawTarget.length === 0) {
            return { ok: false, message: null, error: "Cannot reveal an empty path" }
          }

          if (input.sessionId !== null) {
            const { lexicalRoots, realRoots } = withReadOnlyQuery(db, () =>
              querySessionRoots(db, input.sessionId!)
            )
            const candidates: string[] = []
            if (path.isAbsolute(rawTarget)) candidates.push(path.resolve(rawTarget))
            for (const base of lexicalRoots) {
              candidates.push(path.resolve(base, `.${path.sep}${rawTarget}`))
            }
            for (const candidate of candidates) {
              if (!isWithinRoots(candidate, lexicalRoots)) continue
              try {
                const real = fs.realpathSync(candidate)
                if (!isWithinRoots(real, realRoots)) continue
                revealedPaths.push(real)
                return { ok: true, message: real, error: null }
              } catch {
                // Continue checking remaining session root candidates.
              }
            }
            return {
              ok: false,
              message: null,
              error: "Target path is outside session roots or does not exist"
            }
          }

          const knownAllowlist = new Set<string>([
            path.resolve(paths.dbPath),
            path.resolve(`${paths.dbPath}-wal`),
            path.resolve(paths.settingsPath),
            path.resolve(paths.dataDir),
            path.resolve(paths.configDir),
            path.resolve(paths.writerLockPath)
          ])

          withReadOnlyQuery(db, () => {
            const sessionPaths = db
              .query<{ project_path: string | null; jsonl_path: string | null }, []>(
                "SELECT project_path, jsonl_path FROM sessions"
              )
              .all()
            for (const row of sessionPaths) {
              if (row.project_path && path.isAbsolute(row.project_path)) {
                knownAllowlist.add(path.resolve(row.project_path))
              }
              if (row.jsonl_path && path.isAbsolute(row.jsonl_path)) {
                knownAllowlist.add(path.resolve(row.jsonl_path))
              }
            }
            if (hasTable(db, "memories")) {
              const memPaths = db
                .query<
                  {
                    path: string | null
                    project: string | null
                    session_id: string | null
                  },
                  []
                >("SELECT path, project, session_id FROM memories WHERE path IS NOT NULL")
                .all()
              for (const mem of memPaths) {
                if (!mem.path || !path.isAbsolute(mem.path)) continue
                const { lexicalRoots, realRoots } = collectMemoryAllowedRoots(db, mem)
                const safeMem = resolveSafeRegularFileInRoots(mem.path, lexicalRoots, realRoots)
                if (safeMem !== null) {
                  knownAllowlist.add(path.resolve(mem.path))
                  knownAllowlist.add(safeMem)
                }
              }
            }
          })

          const resolvedCandidate = path.resolve(rawTarget)
          if (!knownAllowlist.has(resolvedCandidate) || !fs.existsSync(resolvedCandidate)) {
            return {
              ok: false,
              message: null,
              error: "Reveal target is not an existing allowlisted Obelisk path"
            }
          }

          const real = fs.realpathSync(resolvedCandidate)
          revealedPaths.push(real)
          return { ok: true, message: real, error: null }
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    openFileRef: (input: OpenFileRefInput) =>
      Effect.try({
        try: (): ActionResult => {
          const paths = resolvePaths()
          const { editorScheme } = readSettingsFile(paths.settingsPath)

          let resolvedRealFile: string | null = null

          if (input.sessionId !== null) {
            const { lexicalRoots, realRoots } = withReadOnlyQuery(db, () =>
              querySessionRoots(db, input.sessionId!)
            )
            resolvedRealFile = resolveSafeRegularFileInRoots(
              input.path,
              lexicalRoots,
              realRoots
            )
          } else if (input.memoryId !== null) {
            const memory = withReadOnlyQuery(db, () =>
              hasTable(db, "memories")
                ? db
                    .query<
                      {
                        path: string | null
                        project: string | null
                        session_id: string | null
                      },
                      [string]
                    >("SELECT path, project, session_id FROM memories WHERE id = ?")
                    .get(input.memoryId!)
                : null
            )
            if (memory !== null) {
              const { lexicalRoots, realRoots } = withReadOnlyQuery(db, () =>
                collectMemoryAllowedRoots(db, memory)
              )
              const extraBaseDir =
                typeof memory.path === "string" && path.isAbsolute(memory.path)
                  ? path.dirname(path.resolve(memory.path))
                  : null
              resolvedRealFile = resolveSafeRegularFileInRoots(
                input.path,
                lexicalRoots,
                realRoots,
                extraBaseDir
              )
            }
          } else {
            return {
              ok: false,
              message: null,
              error: "File reference requires a sessionId or memoryId scope"
            }
          }

          if (resolvedRealFile === null) {
            return {
              ok: false,
              message: null,
              error: "Blocked unsafe, non-regular, or out-of-root file reference"
            }
          }

          const editorUrl = buildEditorUrl({
            scheme: editorScheme,
            filePath: resolvedRealFile,
            line: input.line,
            column: input.column
          })

          openedRefs.push({
            path: resolvedRealFile,
            url: editorUrl,
            sessionId: input.sessionId,
            memoryId: input.memoryId,
            line: input.line,
            column: input.column
          })

          return {
            ok: true,
            message: editorUrl,
            error: null
          }
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    runBuild: () =>
      Effect.try({
        try: (): BuildResult => {
          const paths = resolvePaths()
          if (options.onBuild) {
            const customResult = options.onBuild({ db, paths })
            if (customResult !== undefined) {
              if (customResult.ok) {
                simulatedDbExists = true
              }
              return customResult
            }
          }
          simulatedDbExists = true
          return {
            ok: true,
            db: paths.dbPath,
            error: null,
            duration_ms: 4
          }
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    setSpotlightExcluded: (input: SpotlightInput) =>
      Effect.try({
        try: (): SpotlightResult => {
          const paths = resolvePaths()
          const markerPath = path.join(paths.dataDir, ".metadata_never_index")
          try {
            if (input.excluded) {
              fs.mkdirSync(paths.dataDir, { recursive: true })
              fs.writeFileSync(markerPath, "")
            } else if (fs.existsSync(markerPath)) {
              fs.unlinkSync(markerPath)
            }
            return {
              excluded: fs.existsSync(markerPath),
              marker_path: markerPath,
              error: null
            }
          } catch (err) {
            return {
              excluded: fs.existsSync(markerPath),
              marker_path: markerPath,
              error: err instanceof Error ? err.message : String(err)
            }
          }
        },
        catch: (err) =>
          new HostBridgeError({
            message: err instanceof Error ? err.message : String(err)
          })
      }),

    copyText: (text: string) =>
      Effect.sync(() => {
        copiedTexts.push(text)
        return true
      })
  }

  const layer = Layer.succeed(ObeliskHost, host)
  const domainLayer = ObeliskDomainLayer.pipe(Layer.provideMerge(layer))
  const appLayer = Query.layer().pipe(Layer.provideMerge(domainLayer))

  const close = (): void => {
    if (isClosed) return
    isClosed = true
    const pending = [...waiters]
    waiters.clear()
    for (const waiter of pending) {
      waiter.resume(
        Effect.fail(new HostBridgeError({ message: "Fixture database closed" }))
      )
    }
    db.close()
    if (ownsHomeDir) {
      removeFixtureTempDir(homeDir)
    }
  }

  return {
    db,
    host,
    layer,
    appLayer,
    homeDir,
    resolvePaths,
    seedSession,
    seedMessage,
    seedToolCall,
    seedToolResult,
    seedSubagent,
    seedWorkflow,
    seedWorkflowAgent,
    seedSummary,
    seedMemory,
    notifyDatabaseChange,
    revealedPaths,
    openedRefs,
    copiedTexts,
    close
  }
}
