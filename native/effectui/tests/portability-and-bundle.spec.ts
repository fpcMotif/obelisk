// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { afterEach, describe, expect, test } from "bun:test"
import * as Cause from "effect/Cause"
import * as Effect from "effect/Effect"
import * as Exit from "effect/Exit"
import * as Fiber from "effect/Fiber"
import * as Layer from "effect/Layer"
import * as Scope from "effect/Scope"
import * as Renderer from "effect/ui/Renderer"
import type * as View from "effect/ui/View"
import * as fs from "node:fs"
import * as path from "node:path"
import { fileURLToPath } from "node:url"
import * as vm from "node:vm"
import * as ts from "typescript"
import {
  OBELISK_SERVICE_NAMES,
  ObeliskApp,
  ObeliskDomainLayer
} from "../src/app/index.js"
import type {
  CatalogueInput,
  FacetsInput,
  MemoriesInput,
  MemoryBodyInput,
  OpenFileRefInput,
  RevealPathInput,
  SessionRowsInput,
  SpotlightInput,
  SubagentRowsInput,
  WaitDatabaseChangeInput
} from "../src/app/schemas.js"
import {
  createSqliteFixtureHost,
  makeFixtureTempDir,
  removeFixtureTempDir,
  type SqliteFixtureHost
} from "./helpers/sqlite-fixture-service.js"

const EFFECTUI_ROOT = fileURLToPath(new URL("../", import.meta.url))
const APP_SRC_DIR = path.join(EFFECTUI_ROOT, "src", "app")
const ENTRY_TS_PATH = path.join(EFFECTUI_ROOT, "src", "hosts", "swiftui", "entry.ts")
const SHIPPED_BUNDLE_PATH = path.join(
  EFFECTUI_ROOT,
  "mac",
  "Sources",
  "ObeliskMac",
  "Resources",
  "App.jsbundle"
)

const SKIPPED_WALK_DIRS = new Set(["node_modules", ".build", "dist", ".git"])

const FORBIDDEN_DOM_AND_RUNTIME_GLOBALS = new Set([
  "window",
  "document",
  "navigator",
  "localStorage",
  "sessionStorage",
  "HTMLElement",
  "HTMLInputElement",
  "Element",
  "Document",
  "Window",
  "MutationObserver",
  "XMLHttpRequest",
  "requestAnimationFrame",
  "Bun",
  "Deno"
])

function walkFilesByExtension(
  rootDir: string,
  extensions: ReadonlyArray<string>
): string[] {
  const collected: string[] = []
  const visit = (currentDir: string): void => {
    const entries = fs.readdirSync(currentDir, { withFileTypes: true })
    for (const entry of entries) {
      if (SKIPPED_WALK_DIRS.has(entry.name)) continue
      const fullPath = path.join(currentDir, entry.name)
      if (entry.isDirectory()) {
        visit(fullPath)
      } else if (entry.isFile() && extensions.some((ext) => entry.name.endsWith(ext))) {
        collected.push(fullPath)
      }
    }
  }
  visit(rootDir)
  return collected.sort()
}

function isAllowedAppModuleSpecifier(specifier: string): boolean {
  return (
    specifier === "effect" ||
    specifier.startsWith("effect/") ||
    specifier.startsWith("./") ||
    specifier.startsWith("../")
  )
}

interface StaticAuditResult {
  readonly specifiers: string[]
  readonly forbiddenSpecifiers: string[]
  readonly attrCalls: string[]
  readonly customTags: string[]
  readonly forbiddenGlobalRefs: string[]
}

function auditAppSourceFile(filePath: string): StaticAuditResult {
  const sourceText = fs.readFileSync(filePath, "utf8")
  const relPath = path.relative(EFFECTUI_ROOT, filePath)
  const sourceFile = ts.createSourceFile(
    filePath,
    sourceText,
    ts.ScriptTarget.ES2022,
    true,
    ts.ScriptKind.TS
  )

  const specifiers: string[] = []
  const forbiddenSpecifiers: string[] = []
  const attrCalls: string[] = []
  const customTags: string[] = []
  const forbiddenGlobalRefs: string[] = []

  const recordSpecifier = (node: ts.Node, spec: string): void => {
    specifiers.push(spec)
    if (!isAllowedAppModuleSpecifier(spec)) {
      const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
      forbiddenSpecifiers.push(`${relPath}:${line + 1} -> "${spec}"`)
    }
  }

  const visit = (node: ts.Node): void => {
    if (
      ts.isImportDeclaration(node) &&
      node.moduleSpecifier &&
      ts.isStringLiteralLike(node.moduleSpecifier)
    ) {
      recordSpecifier(node.moduleSpecifier, node.moduleSpecifier.text)
    } else if (
      ts.isExportDeclaration(node) &&
      node.moduleSpecifier &&
      ts.isStringLiteralLike(node.moduleSpecifier)
    ) {
      recordSpecifier(node.moduleSpecifier, node.moduleSpecifier.text)
    } else if (
      ts.isCallExpression(node) &&
      node.expression.kind === ts.SyntaxKind.ImportKeyword
    ) {
      const firstArg = node.arguments[0]
      if (firstArg !== undefined && ts.isStringLiteralLike(firstArg)) {
        recordSpecifier(firstArg, firstArg.text)
      } else {
        const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
        forbiddenSpecifiers.push(`${relPath}:${line + 1} -> dynamic non-literal import()`)
      }
    }

    if (
      ts.isCallExpression(node) &&
      ts.isPropertyAccessExpression(node.expression) &&
      node.expression.name.text === "attr"
    ) {
      const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
      attrCalls.push(`${relPath}:${line + 1}`)
    }

    if (
      (ts.isStringLiteralLike(node) || ts.isNoSubstitutionTemplateLiteral(node)) &&
      node.text.startsWith("custom:")
    ) {
      const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
      customTags.push(`${relPath}:${line + 1} -> "${node.text}"`)
    } else if (ts.isTemplateHead(node) && node.text.startsWith("custom:")) {
      const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
      customTags.push(`${relPath}:${line + 1} -> \`${node.text}...\``)
    }

    if (ts.isIdentifier(node) && FORBIDDEN_DOM_AND_RUNTIME_GLOBALS.has(node.text)) {
      const parent = node.parent
      const isPropertyName =
        (ts.isPropertyAccessExpression(parent) && parent.name === node) ||
        (ts.isPropertyAssignment(parent) && parent.name === node) ||
        (ts.isPropertySignature(parent) && parent.name === node) ||
        (ts.isPropertyDeclaration(parent) && parent.name === node) ||
        (ts.isMethodDeclaration(parent) && parent.name === node)
      if (!isPropertyName) {
        const { line } = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile))
        forbiddenGlobalRefs.push(`${relPath}:${line + 1} -> ${node.text}`)
      }
    }

    ts.forEachChild(node, visit)
  }

  visit(sourceFile)

  if (sourceText.includes(".attr(") && attrCalls.length === 0) {
    attrCalls.push(`${relPath} (raw .attr( match)`)
  }
  if (
    (sourceText.includes('"custom:') ||
      sourceText.includes("'custom:") ||
      sourceText.includes("`custom:")) &&
    customTags.length === 0
  ) {
    customTags.push(`${relPath} (raw custom: match)`)
  }

  return {
    specifiers,
    forbiddenSpecifiers,
    attrCalls,
    customTags,
    forbiddenGlobalRefs
  }
}

// ============================================================================
// Suite B Standalone Custom Renderer.Host<CustomNode> (NativeScript / NSH sim)
// (~50 lines, zero effect-swiftui imports, zero TestHost imports)
// ============================================================================

interface CustomNode {
  readonly kind: "root" | "element" | "text"
  readonly tag: string
  text: string
  readonly attrs: Map<string, string>
  readonly props: Map<string, unknown>
  readonly children: CustomNode[]
  parent: CustomNode | undefined
  handlers: Readonly<Record<string, View.Handler<unknown, any>>>
  dispatch: Renderer.Dispatch | undefined
  options: Readonly<Record<string, View.EventOptions>>
}

function makeCustomNode(kind: CustomNode["kind"], tag: string, text = ""): CustomNode {
  return {
    kind,
    tag,
    text,
    attrs: new Map(),
    props: new Map(),
    children: [],
    parent: undefined,
    handlers: {},
    dispatch: undefined,
    options: {}
  }
}

function createStandaloneCustomHost(): {
  readonly rootContainer: CustomNode
  readonly host: Renderer.Host<CustomNode>
  readonly getAttrCallCount: () => number
} {
  let attrCallCount = 0
  const rootContainer = makeCustomNode("root", "root")
  const unlink = (node: CustomNode): void => {
    if (!node.parent) return
    const idx = node.parent.children.indexOf(node)
    if (idx >= 0) node.parent.children.splice(idx, 1)
    node.parent = undefined
  }
  const host: Renderer.Host<CustomNode> = {
    elements: ["obelisk-ui"],
    controlled: new Set(["checked", "value"]),
    runsMounts: true,
    createElement: (tag) => makeCustomNode("element", tag),
    createText: (text) => makeCustomNode("text", "#text", text),
    setText: (node, text) => {
      node.text = text
    },
    setAttr: (node, name, value) => {
      attrCallCount += 1
      if (value === undefined) node.attrs.delete(name)
      else node.attrs.set(name, value)
    },
    setProp: (node, name, value) => {
      if (value === undefined) node.props.delete(name)
      else node.props.set(name, value)
    },
    insertBefore: (parent, node, ref) => {
      if (node === ref) return
      unlink(node)
      node.parent = parent
      if (ref === undefined) parent.children.push(node)
      else {
        const idx = parent.children.indexOf(ref)
        parent.children.splice(idx >= 0 ? idx : parent.children.length, 0, node)
      }
    },
    remove: (node) => unlink(node),
    parentOf: (node) => node.parent,
    nextOf: (node) => {
      if (!node.parent) return undefined
      const idx = node.parent.children.indexOf(node)
      return idx >= 0 ? node.parent.children[idx + 1] : undefined
    },
    setEvents: (node, handlers, dispatch, options) => {
      node.handlers = handlers
      node.dispatch = dispatch
      node.options = options
    }
  }
  return { rootContainer, host, getAttrCallCount: () => attrCallCount }
}

function findCustomNode(
  root: CustomNode,
  predicate: (node: CustomNode) => boolean
): CustomNode | undefined {
  if (predicate(root)) return root
  for (const child of root.children) {
    const match = findCustomNode(child, predicate)
    if (match !== undefined) return match
  }
  return undefined
}

function findCustomById(root: CustomNode, id: string): CustomNode | undefined {
  return findCustomNode(root, (n) => n.props.get("accessibilityIdentifier") === id)
}

function collectCustomStrings(root: CustomNode): string[] {
  const texts: string[] = []
  const visit = (node: CustomNode): void => {
    if (node.kind === "text" && node.text.length > 0) {
      texts.push(node.text)
    }
    for (const key of ["value", "title", "source", "placeholder"]) {
      const val = node.props.get(key)
      if (typeof val === "string" && val.length > 0) {
        texts.push(val)
      }
    }
    for (const child of node.children) visit(child)
  }
  visit(root)
  return texts
}

function fireCustomEvent(node: CustomNode, eventName: string, payload?: unknown): void {
  const handler = node.handlers[eventName]
  if (handler === undefined || node.dispatch === undefined) {
    throw new Error(
      `CustomHost node <${node.tag}> (id=${String(node.props.get("accessibilityIdentifier") ?? "none")}) has no '${eventName}' handler`
    )
  }
  if (eventName === "change" && node.tag === "textField" && typeof payload === "string") {
    node.props.set("value", payload)
  } else if (eventName === "change" && node.tag === "checkbox" && typeof payload === "boolean") {
    node.props.set("checked", payload)
  }
  node.dispatch(eventName, handler, payload)
}

async function waitForCondition(
  predicate: () => boolean,
  describeFailure: () => string,
  timeoutMs = 2_500
): Promise<void> {
  const deadline = performance.now() + timeoutMs
  while (true) {
    await Promise.resolve()
    if (predicate()) return
    if (performance.now() >= deadline) {
      throw new Error(`Timed out waiting for condition: ${describeFailure()}`)
    }
    await new Promise<void>((resolve) => {
      setTimeout(resolve, 1)
    })
  }
}

// ============================================================================
// Shared Multi-Provider Fixture Seeding (Claude + Codex + ADR-0007 + Memories)
// ============================================================================

interface SeededPortabilityWorkspace {
  readonly fixture: SqliteFixtureHost
  readonly projectDir: string
  readonly fileBackedMemoryPath: string
  readonly getBuildCount: () => number
}

function createSeededPortabilityWorkspace(
  trackFixture: (fixture: SqliteFixtureHost) => void,
  trackTempDir: (dir: string) => void
): SeededPortabilityWorkspace {
  const projectDir = makeFixtureTempDir("obelisk-portability-proj-")
  trackTempDir(projectDir)

  const srcDir = path.join(projectDir, "src")
  const memoriesDir = path.join(projectDir, ".obelisk", "memories")
  fs.mkdirSync(srcDir, { recursive: true })
  fs.mkdirSync(memoriesDir, { recursive: true })

  const engineFilePath = path.join(srcDir, "engine.ts")
  fs.writeFileSync(
    engineFilePath,
    "export const pollingMs = 0; // FSEvents zero-polling\n",
    "utf8"
  )

  const fileBackedMemoryPath = path.join(memoriesDir, "file-backed-note.md")
  fs.writeFileSync(
    fileBackedMemoryPath,
    "# File-Backed WAL Memory\n\nResolved on demand via `GetMemoryBody` inside validated project roots.\n",
    "utf8"
  )

  let buildCount = 0
  const fixture = createSqliteFixtureHost({
    syncMemoryColumns: true,
    onDisk: true,
    onBuild: ({ db, paths }) => {
      buildCount += 1
      db.query(
        `INSERT OR REPLACE INTO sessions (
          id, title, project, project_path, started_at, ended_at,
          git_branch, version, message_count, jsonl_path, source, started_by
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
      ).run(
        `sess-rebuilt-${buildCount}`,
        `Rebuilt index session #${buildCount}`,
        "obelisk-ui",
        projectDir,
        "2026-12-10T13:00:00Z",
        "2026-12-10T13:05:00Z",
        "effectui",
        "0.2.0",
        2,
        null,
        "claude",
        null
      )
      return {
        ok: true,
        db: paths.dbPath,
        error: null,
        duration_ms: 7
      }
    }
  })
  trackFixture(fixture)

  // 1. Codex session (newest COALESCE(ended_at, started_at) -> 11:30:00Z -> rank #1)
  fixture.seedSession({
    id: "sess-codex-2",
    source: "codex",
    title: "Codex WAL vector FTS5 optimization",
    project: "obelisk-core",
    project_path: projectDir,
    started_at: "2026-12-10T09:00:00Z",
    ended_at: "2026-12-10T11:30:00Z",
    git_branch: "feat/wal-fts5",
    message_count: 2
  })
  fixture.seedMessage({
    uuid: "codex-msg-1",
    session_id: "sess-codex-2",
    source: "codex",
    type: "user",
    role: "user",
    timestamp: "2026-12-10T09:01:00Z",
    text: "Optimize holographicWalIndex FTS5 lookup for zero-lock readers."
  })
  fixture.seedMessage({
    uuid: "codex-msg-2",
    session_id: "sess-codex-2",
    source: "codex",
    type: "assistant",
    role: "assistant",
    timestamp: "2026-12-10T11:29:00Z",
    model: "gpt-5-codex",
    text: "Implemented holographicWalIndex FTS5 snippet query with query_only = 1."
  })

  // 2. Claude tie-breaker session (COALESCE = 10:45:00Z, id "sess-claude-tie" > "sess-claude-1" -> rank #2)
  fixture.seedSession({
    id: "sess-claude-tie",
    source: "claude",
    title: "Claude tie-breaker session",
    project: "obelisk-ui",
    project_path: projectDir,
    started_at: "2026-12-10T10:45:00Z",
    ended_at: null,
    git_branch: "effectui",
    message_count: 1
  })
  fixture.seedMessage({
    uuid: "tie-msg-1",
    session_id: "sess-claude-tie",
    source: "claude",
    type: "user",
    role: "user",
    timestamp: "2026-12-10T10:45:00Z",
    text: "Verify deterministic tie-breaker ordering on identical timestamps."
  })

  // 3. Claude rich ADR-0007 session (COALESCE = 10:45:00Z, id "sess-claude-1" -> rank #3)
  fixture.seedSession({
    id: "sess-claude-1",
    source: "claude",
    title: "Claude ADR-0007 canonical timeline port",
    project: "obelisk-ui",
    project_path: projectDir,
    started_at: "2026-12-10T10:00:00Z",
    ended_at: "2026-12-10T10:45:00Z",
    git_branch: "effectui",
    message_count: 4
  })
  fixture.seedMessage({
    uuid: "claude-u1",
    session_id: "sess-claude-1",
    source: "claude",
    type: "user",
    role: "user",
    timestamp: "2026-12-10T10:01:00Z",
    cwd: projectDir,
    text: "Patch engine.ts, apply unified bridge patch, and run subagent WAL audit."
  })
  fixture.seedMessage({
    uuid: "claude-a1",
    session_id: "sess-claude-1",
    source: "claude",
    type: "assistant",
    role: "assistant",
    parent_uuid: "claude-u1",
    timestamp: "2026-12-10T10:02:00Z",
    model: "claude-opus-4-6",
    input_tokens: 1420,
    output_tokens: 530,
    turn_duration_ms: 2800,
    cwd: projectDir,
    text: "Applied structured edit, unified patch, and launched subagent audit."
  })
  // :think child row folded onto claude-a1
  fixture.seedMessage({
    uuid: "claude-a1:think",
    session_id: "sess-claude-1",
    source: "claude",
    type: "assistant",
    role: "assistant",
    parent_uuid: "claude-a1",
    content_type: "thinking",
    timestamp: "2026-12-10T10:02:00Z",
    text: "Verifying platform-free vocabulary boundary before editing engine.ts."
  })
  // Hidden row that must never render in ADR-0007 visible timeline
  fixture.seedMessage({
    uuid: "claude-hidden-1",
    session_id: "sess-claude-1",
    source: "claude",
    type: "assistant",
    role: "assistant",
    visibility: "hidden",
    timestamp: "2026-12-10T10:02:30Z",
    text: "HIDDEN_INTERNAL_SYNTHETIC_ROW_NEVER_VISIBLE"
  })

  // Tool 1: old_string / new_string structured diff
  fixture.seedToolCall({
    id: "tc-edit-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    name: "Edit",
    file_path: engineFilePath,
    input_json: JSON.stringify({
      file_path: engineFilePath,
      old_string: "export const pollingMs = 1000;",
      new_string: "export const pollingMs = 0; // FSEvents zero-polling"
    })
  })
  fixture.seedToolResult({
    tool_use_id: "tc-edit-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    file_path: engineFilePath,
    content: "Updated src/engine.ts cleanly",
    is_error: 0
  })

  // Tool 2: *** Begin Patch unified diff
  fixture.seedToolCall({
    id: "tc-patch-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    name: "apply_patch",
    input_json: JSON.stringify({
      patch: [
        "*** Begin Patch",
        "*** Update File: src/hosts/swiftui/bridge.ts",
        "@@ -12,2 +12,2 @@",
        '-const watcherMode = "timer-poll";',
        '+const watcherMode = "fsevents-continuation";',
        " export const ready = true;",
        "*** End Patch"
      ].join("\n")
    })
  })
  fixture.seedToolResult({
    tool_use_id: "tc-patch-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    content: "Applied unified patch to bridge.ts",
    is_error: 0
  })

  // Tool 3: Subagent delegation with child transcript messages and tools
  fixture.seedToolCall({
    id: "tc-subagent-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    name: "Task",
    input_json: JSON.stringify({
      description: "Audit read-only SQLite WAL pragmas"
    })
  })
  fixture.seedToolResult({
    tool_use_id: "tc-subagent-1",
    message_uuid: "claude-a1",
    session_id: "sess-claude-1",
    content: "Subagent WAL audit succeeded",
    is_error: 0
  })
  fixture.seedSubagent({
    agent_id: "subagent-wal-verifier",
    session_id: "sess-claude-1",
    parent_tool_use_id: "tc-subagent-1",
    agent_type: "wal-verifier",
    description: "Verify query_only = 1 and zero heartbeat writes",
    duration_ms: 620,
    total_tokens: 490
  })
  fixture.seedMessage({
    uuid: "sub-u1",
    session_id: "sess-claude-1",
    agent_id: "subagent-wal-verifier",
    type: "user",
    role: "user",
    timestamp: "2026-12-10T10:03:00Z",
    text: "Check PRAGMA query_only and cache_size on reader handle."
  })
  fixture.seedMessage({
    uuid: "sub-a1",
    session_id: "sess-claude-1",
    agent_id: "subagent-wal-verifier",
    type: "assistant",
    role: "assistant",
    timestamp: "2026-12-10T10:03:02Z",
    model: "claude-haiku-4-5",
    text: "Confirmed query_only = 1 and zero writer lock contention in subagent."
  })
  fixture.seedToolCall({
    id: "sub-tc-read-1",
    message_uuid: "sub-a1",
    session_id: "sess-claude-1",
    name: "Read",
    file_path: engineFilePath,
    input_json: JSON.stringify({ file_path: engineFilePath })
  })
  fixture.seedToolResult({
    tool_use_id: "sub-tc-read-1",
    message_uuid: "sub-a1",
    session_id: "sess-claude-1",
    file_path: engineFilePath,
    content: "export const pollingMs = 0; // FSEvents zero-polling",
    is_error: 0
  })

  // 4. Quiet session (untitled -> hidden unless quiet toggle is enabled)
  fixture.seedSession({
    id: "sess-quiet-1",
    source: "claude",
    title: "",
    project: "obelisk-ui",
    project_path: projectDir,
    started_at: "2026-12-09T08:00:00Z",
    ended_at: "2026-12-09T08:05:00Z",
    message_count: 1
  })

  // 5. Memories: sync-ready inline active, file-backed active, and archived tombstone
  fixture.seedMemory({
    id: "mem-sync-inline",
    session_id: "sess-claude-1",
    project: "obelisk-ui",
    message_start: "claude-u1",
    message_end: "claude-a1",
    summary: "Stage 1 portable UI boundary invariant",
    created_at: "2026-12-10T11:00:00Z",
    updated_at: "2026-12-10T12:00:00Z",
    body: "Components under `src/app/` depend exclusively on `effect` and `effect/ui`.",
    deleted_at: null
  })
  fixture.seedMemory({
    id: "mem-file-backed",
    session_id: "sess-codex-2",
    project: "obelisk-core",
    path: fileBackedMemoryPath,
    summary: "File-backed WAL memory note",
    created_at: "2026-12-10T10:00:00Z",
    updated_at: "2026-12-10T11:15:00Z",
    body: null,
    deleted_at: null
  })
  fixture.seedMemory({
    id: "mem-archived-tombstone",
    session_id: "sess-claude-1",
    project: "obelisk-ui",
    summary: "Archived Electron heartbeat note",
    created_at: "2026-12-08T09:00:00Z",
    updated_at: "2026-12-10T11:45:00Z",
    body: "Retired `__app_heartbeat__` writes in favor of read-only WAL access.",
    deleted_at: "2026-12-10T11:45:00Z",
    deleted_reason: "read-only WAL contract"
  })

  return {
    fixture,
    projectDir,
    fileBackedMemoryPath,
    getBuildCount: () => buildCount
  }
}

// ============================================================================
// Suite C Mock JavaScriptCore Surface Bridge for node:vm Execution
// ============================================================================

interface MockJscNode {
  readonly id: number
  readonly kind: string
  readonly props: Record<string, string>
  readonly children: MockJscNode[]
  parent: MockJscNode | null
  listener:
    | ((
        payload?: unknown,
        channel?: true | "submit" | "sort" | "accessibilityAction"
      ) => void)
    | null
}

function createMockJavaScriptCoreBridge(fixture: SqliteFixtureHost) {
  let nextNodeId = 1
  let nextServiceCallId = 1
  const activeServiceFibers = new Map<number, Fiber.Fiber<unknown, unknown>>()
  const serviceCallLog: string[] = []
  const bridgeErrors: string[] = []

  const makeNode = (kind: string, initialValue = ""): MockJscNode => ({
    id: nextNodeId++,
    kind,
    props: initialValue.length > 0 ? { value: initialValue } : {},
    children: [],
    parent: null,
    listener: null
  })

  const rootNode = makeNode("root")

  const invokeNativeService = (
    name: string,
    rawInput: unknown
  ): Effect.Effect<unknown, unknown> => {
    switch (name) {
      case OBELISK_SERVICE_NAMES.getBootstrap:
        return fixture.host.getBootstrap()
      case OBELISK_SERVICE_NAMES.queryCatalogue:
        return fixture.host.queryCatalogue(rawInput as CatalogueInput)
      case OBELISK_SERVICE_NAMES.queryFacets:
        return fixture.host.queryFacets(rawInput as FacetsInput)
      case OBELISK_SERVICE_NAMES.querySessionRows:
        return fixture.host.querySessionRows(rawInput as SessionRowsInput)
      case OBELISK_SERVICE_NAMES.querySubagentRows:
        return fixture.host.querySubagentRows(rawInput as SubagentRowsInput)
      case OBELISK_SERVICE_NAMES.queryMemories:
        return fixture.host.queryMemories(rawInput as MemoriesInput)
      case OBELISK_SERVICE_NAMES.readMemoryBody:
        return fixture.host.readMemoryBody(rawInput as MemoryBodyInput)
      case OBELISK_SERVICE_NAMES.waitDatabaseChange:
        return fixture.host.waitDatabaseChange(rawInput as WaitDatabaseChangeInput)
      case OBELISK_SERVICE_NAMES.revealPath:
        return fixture.host.revealPath(rawInput as RevealPathInput)
      case OBELISK_SERVICE_NAMES.openFileRef:
        return fixture.host.openFileRef(rawInput as OpenFileRefInput)
      case OBELISK_SERVICE_NAMES.runBuild:
        return fixture.host.runBuild()
      case OBELISK_SERVICE_NAMES.setSpotlightExcluded:
        return fixture.host.setSpotlightExcluded(rawInput as SpotlightInput)
      default:
        return Effect.fail(new Error(`Unregistered native service: ${name}`))
    }
  }

  const sandbox: Record<string, unknown> = {
    __suRoot: rootNode,
    __suCreate(kind: string, value: string): MockJscNode {
      return makeNode(kind, value)
    },
    __suInsert(parent: MockJscNode, node: MockJscNode, before: MockJscNode | null): void {
      if (node.parent !== null) {
        const oldIdx = node.parent.children.indexOf(node)
        if (oldIdx >= 0) node.parent.children.splice(oldIdx, 1)
      }
      node.parent = parent
      if (before !== null) {
        const refIdx = parent.children.indexOf(before)
        parent.children.splice(refIdx >= 0 ? refIdx : parent.children.length, 0, node)
      } else {
        parent.children.push(node)
      }
    },
    __suRemove(node: MockJscNode): void {
      if (node.parent !== null) {
        const idx = node.parent.children.indexOf(node)
        if (idx >= 0) node.parent.children.splice(idx, 1)
        node.parent = null
      }
    },
    __suSet(node: MockJscNode, key: string, value: string): void {
      node.props[key] = value
    },
    __suListen(node: MockJscNode, callback: MockJscNode["listener"]): void {
      node.listener = callback
    },
    __suCopyText(text: string): boolean {
      fixture.copiedTexts.push(text)
      return true
    },
    __suServiceStart(
      name: string,
      inputJson: string,
      receive: (event: string, payload: string) => void
    ): number {
      const id = nextServiceCallId++
      serviceCallLog.push(name)
      let parsedInput: unknown
      try {
        parsedInput = JSON.parse(inputJson)
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err)
        bridgeErrors.push(`Invalid service JSON on ${name}: ${msg}`)
        receive("error", msg)
        return id
      }

      const fiber = Effect.runFork(invokeNativeService(name, parsedInput))
      activeServiceFibers.set(id, fiber)
      fiber.addObserver((exit) => {
        activeServiceFibers.delete(id)
        if (exit._tag === "Success") {
          receive("result", JSON.stringify(exit.value))
        } else if (!Cause.hasInterruptsOnly(exit.cause)) {
          receive("error", Cause.pretty(exit.cause))
        }
      })
      return id
    },
    __suServiceStop(id: number): void {
      const fiber = activeServiceFibers.get(id)
      if (fiber !== undefined) {
        activeServiceFibers.delete(id)
        Effect.runFork(Fiber.interrupt(fiber))
      }
    },
    setTimeout,
    clearTimeout,
    queueMicrotask,
    console: {
      log: () => undefined,
      info: () => undefined,
      debug: () => undefined,
      warn: (...args: unknown[]) => {
        bridgeErrors.push(`console.warn: ${args.map(String).join(" ")}`)
      },
      error: (...args: unknown[]) => {
        bridgeErrors.push(`console.error: ${args.map(String).join(" ")}`)
      }
    }
  }

  return {
    rootNode,
    sandbox,
    activeServiceFibers,
    serviceCallLog,
    bridgeErrors
  }
}

function findJscNode(
  root: MockJscNode,
  predicate: (node: MockJscNode) => boolean
): MockJscNode | undefined {
  if (predicate(root)) return root
  for (const child of root.children) {
    const match = findJscNode(child, predicate)
    if (match !== undefined) return match
  }
  return undefined
}

function findJscById(root: MockJscNode, id: string): MockJscNode | undefined {
  return findJscNode(root, (n) => n.props["accessibilityIdentifier"] === id)
}

function collectJscStrings(root: MockJscNode): string[] {
  const out: string[] = []
  const visit = (node: MockJscNode): void => {
    for (const key of ["value", "title", "source", "placeholder"]) {
      const val = node.props[key]
      if (typeof val === "string" && val.length > 0) {
        out.push(val)
      }
    }
    for (const child of node.children) visit(child)
  }
  visit(root)
  return out
}

function triggerJscListener(
  node: MockJscNode | undefined,
  label: string,
  payload?: unknown,
  channel?: true | "submit" | "sort" | "accessibilityAction"
): void {
  if (node === undefined) {
    throw new Error(`JSC bridge node not found: ${label}`)
  }
  if (node.listener === null) {
    throw new Error(`JSC bridge node <${node.kind}> (${label}) has no active __suListen callback`)
  }
  node.listener(payload, channel)
}

// ============================================================================
// Test Suites A, B, and C
// ============================================================================

describe("Stage 1 Effect UI Portability Boundary, Custom Host Simulation & Shipped App.jsbundle", () => {
  const activeFixtures: SqliteFixtureHost[] = []
  const tempDirs: string[] = []
  const openScopes: Scope.Closeable[] = []

  afterEach(async () => {
    while (openScopes.length > 0) {
      const scope = openScopes.pop()
      if (scope !== undefined) {
        await Effect.runPromise(Scope.close(scope, Exit.void))
      }
    }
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

  describe("Suite A — Platform-Free Static Boundary Audit", () => {
    test("src/app/**/*.ts uses only effect / relative imports, zero DOM or host globals, zero .attr(), and zero custom:* tags", () => {
      const appFiles = walkFilesByExtension(APP_SRC_DIR, [".ts"])
      expect(appFiles.length).toBeGreaterThanOrEqual(12)

      const allForbiddenSpecifiers: string[] = []
      const allAttrCalls: string[] = []
      const allCustomTags: string[] = []
      const allForbiddenGlobals: string[] = []
      let totalImportsAudited = 0

      for (const filePath of appFiles) {
        const audit = auditAppSourceFile(filePath)
        totalImportsAudited += audit.specifiers.length
        allForbiddenSpecifiers.push(...audit.forbiddenSpecifiers)
        allAttrCalls.push(...audit.attrCalls)
        allCustomTags.push(...audit.customTags)
        allForbiddenGlobals.push(...audit.forbiddenGlobalRefs)
      }

      expect(totalImportsAudited).toBeGreaterThan(20)
      expect(allForbiddenSpecifiers).toEqual([])
      expect(allAttrCalls).toEqual([])
      expect(allCustomTags).toEqual([])
      expect(allForbiddenGlobals).toEqual([])
    })

    test("every .ts and .swift file under native/effectui/ carries SPDX-License-Identifier: AGPL-3.0-only", () => {
      const sourceFiles = walkFilesByExtension(EFFECTUI_ROOT, [".ts", ".swift"])
      expect(sourceFiles.length).toBeGreaterThanOrEqual(25)

      const missingHeaderFiles: string[] = []
      for (const filePath of sourceFiles) {
        const head = fs.readFileSync(filePath, "utf8").slice(0, 400)
        if (!head.includes("SPDX-License-Identifier: AGPL-3.0-only")) {
          missingHeaderFiles.push(path.relative(EFFECTUI_ROOT, filePath))
        }
      }

      expect(missingHeaderFiles).toEqual([])
    })
  })

  describe("Suite B — Custom Renderer.Host<CustomNode> Portability Proof (NativeScript / NSH simulation)", () => {
    test("mounts ObeliskApp on a standalone in-memory Renderer.Host<CustomNode> and drives all 4 Stage 1 screens end-to-end", async () => {
      const { fixture, getBuildCount } = createSeededPortabilityWorkspace(
        (f) => activeFixtures.push(f),
        (d) => tempDirs.push(d)
      )
      const { rootContainer, host, getAttrCallCount } = createStandaloneCustomHost()

      const scope = Scope.makeUnsafe()
      openScopes.push(scope)

      const liveLayer = ObeliskDomainLayer.pipe(Layer.provideMerge(fixture.layer))
      const root = await Effect.runPromise(
        Effect.gen(function*() {
          const env = yield* Layer.build(liveLayer)
          return yield* Renderer.mount(ObeliskApp, {}, rootContainer).pipe(
            Effect.provide(env),
            Effect.provideService(Renderer.Renderer, { host })
          )
        }).pipe(Scope.provide(scope))
      )

      // ----------------------------------------------------------------------
      // 1) Sessions Catalogue: initial ordering, FTS5 search, source/project/quiet filters
      // ----------------------------------------------------------------------
      await waitForCondition(
        () => findCustomById(rootContainer, "sessions-catalogue-list") !== undefined,
        () => `Sessions list not mounted; texts=${JSON.stringify(collectCustomStrings(rootContainer))}`
      )

      const initialCatalogueList = findCustomById(rootContainer, "sessions-catalogue-list")!
      expect(initialCatalogueList.props.get("rowIDs")).toEqual([
        "sess-codex-2",
        "sess-claude-tie",
        "sess-claude-1"
      ])

      const initialStrings = collectCustomStrings(rootContainer)
      expect(initialStrings).toContain("Obelisk")
      expect(initialStrings).toContain("SQLite Ready")
      expect(initialStrings).toContain("Sessions (4)")
      expect(initialStrings).toContain("Memories (2)")
      expect(initialStrings).toContain("Showing 3 of 3")

      // FTS5 search query in search textField
      const searchField = findCustomById(rootContainer, "sessions-search-field")!
      fireCustomEvent(searchField, "change", "holographicWalIndex")

      await waitForCondition(
        () => collectCustomStrings(rootContainer).includes("FTS5 Evidence Match"),
        () => `FTS5 snippet did not render; texts=${JSON.stringify(collectCustomStrings(rootContainer))}`
      )
      expect(
        findCustomById(rootContainer, "sessions-catalogue-list")?.props.get("rowIDs")
      ).toEqual(["sess-codex-2"])
      expect(
        collectCustomStrings(rootContainer).some((s) => s.includes("holographicWalIndex"))
      ).toBe(true)

      // Clear search
      fireCustomEvent(findCustomById(rootContainer, "sessions-search-clear")!, "press")
      await waitForCondition(
        () =>
          (
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get(
              "rowIDs"
            ) as ReadonlyArray<string> | undefined
          )?.length === 3,
        () => "Catalogue did not restore 3 non-quiet sessions after clearing search"
      )

      // Filter by source ("codex" -> 1 session, then "claude" -> 2 sessions, then "all" -> 3)
      fireCustomEvent(findCustomById(rootContainer, "source-filter-codex")!, "press")
      await waitForCondition(
        () =>
          JSON.stringify(
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get("rowIDs")
          ) === JSON.stringify(["sess-codex-2"]),
        () => "Source filter 'codex' did not narrow catalogue"
      )

      fireCustomEvent(findCustomById(rootContainer, "source-filter-claude")!, "press")
      await waitForCondition(
        () =>
          JSON.stringify(
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get("rowIDs")
          ) === JSON.stringify(["sess-claude-tie", "sess-claude-1"]),
        () => "Source filter 'claude' did not narrow catalogue"
      )

      fireCustomEvent(findCustomById(rootContainer, "source-filter-all")!, "press")
      await waitForCondition(
        () =>
          (
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get(
              "rowIDs"
            ) as ReadonlyArray<string> | undefined
          )?.length === 3,
        () => "Source filter 'all' did not restore catalogue"
      )

      // Filter by project
      const projectsDisclosure = findCustomById(rootContainer, "projects-filter-disclosure")!
      fireCustomEvent(projectsDisclosure, "change", true)
      await waitForCondition(
        () =>
          findCustomNode(
            rootContainer,
            (n) => n.tag === "button" && n.props.get("title") === "obelisk-core (1)"
          ) !== undefined,
        () => "Project filter buttons did not render"
      )
      const coreProjectBtn = findCustomNode(
        rootContainer,
        (n) => n.tag === "button" && n.props.get("title") === "obelisk-core (1)"
      )!
      fireCustomEvent(coreProjectBtn, "press")
      await waitForCondition(
        () =>
          JSON.stringify(
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get("rowIDs")
          ) === JSON.stringify(["sess-codex-2"]),
        () => "Project filter 'obelisk-core' did not narrow catalogue"
      )

      fireCustomEvent(findCustomById(rootContainer, "project-filter-all")!, "press")
      await waitForCondition(
        () =>
          (
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get(
              "rowIDs"
            ) as ReadonlyArray<string> | undefined
          )?.length === 3,
        () => "Project filter 'all' did not restore catalogue"
      )

      // Toggle quiet sessions
      const quietCheckbox = findCustomById(rootContainer, "quiet-sessions-toggle")!
      expect(quietCheckbox.props.get("title")).toBe("Quiet sessions (1)")
      fireCustomEvent(quietCheckbox, "change", true)
      await waitForCondition(
        () =>
          JSON.stringify(
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get("rowIDs")
          ) === JSON.stringify(["sess-quiet-1"]),
        () => "Quiet toggle did not switch to untitled quiet session"
      )
      expect(collectCustomStrings(rootContainer)).toContain("(Untitled session)")

      fireCustomEvent(findCustomById(rootContainer, "quiet-sessions-toggle")!, "change", false)
      await waitForCondition(
        () =>
          (
            findCustomById(rootContainer, "sessions-catalogue-list")?.props.get(
              "rowIDs"
            ) as ReadonlyArray<string> | undefined
          )?.length === 3,
        () => "Quiet toggle off did not restore titled sessions"
      )

      // ----------------------------------------------------------------------
      // 2) Session Detail: ADR-0007 timeline, diffs, tool disclosures & inline Subagent
      // ----------------------------------------------------------------------
      fireCustomEvent(
        findCustomById(rootContainer, "sessions-catalogue-list")!,
        "select",
        "sess-claude-1"
      )
      await waitForCondition(
        () => findCustomById(rootContainer, "session-provenance-header") !== undefined,
        () => "Session detail provenance header did not mount"
      )

      const detailStrings = collectCustomStrings(rootContainer)
      expect(detailStrings).toContain("Claude ADR-0007 canonical timeline port")
      expect(detailStrings).toContain("2 visible messages")
      expect(detailStrings).not.toContain("HIDDEN_INTERNAL_SYNTHETIC_ROW_NEVER_VISIBLE")

      // Both old_string/new_string and unified *** Begin Patch diffs rendered
      expect(findCustomById(rootContainer, "tool-diff-tc-edit-1")).toBeDefined()
      expect(findCustomById(rootContainer, "tool-diff-tc-patch-1")).toBeDefined()
      expect(detailStrings).toContain("Structured diff")
      expect(detailStrings).toContain("Unified patch")
      expect(
        detailStrings.some((s) => s.includes("export const pollingMs = 0; // FSEvents zero-polling"))
      ).toBe(true)
      expect(
        detailStrings.some((s) => s.includes('+const watcherMode = "fsevents-continuation";'))
      ).toBe(true)

      // Expand :think reasoning disclosure + tool input & tool result disclosures
      fireCustomEvent(
        findCustomById(rootContainer, "thinking-disclosure-claude-a1")!,
        "change",
        true
      )
      fireCustomEvent(
        findCustomById(rootContainer, "tool-input-disclosure-tc-edit-1")!,
        "change",
        true
      )
      fireCustomEvent(
        findCustomById(rootContainer, "tool-result-disclosure-tc-edit-1")!,
        "change",
        true
      )
      await waitForCondition(
        () =>
          collectCustomStrings(rootContainer).includes("Updated src/engine.ts cleanly") &&
          collectCustomStrings(rootContainer).includes(
            "Verifying platform-free vocabulary boundary before editing engine.ts."
          ),
        () => "Thinking and tool disclosures did not expand"
      )

      // Expand "Inspect Subagent Transcript" to load GetSubagentDetail inline
      const inspectSubagentBtn = findCustomById(
        rootContainer,
        "inspect-subagent-subagent-wal-verifier"
      )!
      expect(inspectSubagentBtn.props.get("title")).toBe("Inspect Subagent Transcript")
      fireCustomEvent(inspectSubagentBtn, "press")

      await waitForCondition(
        () =>
          findCustomById(rootContainer, "subagent-timeline-subagent-wal-verifier") !==
            undefined &&
          collectCustomStrings(rootContainer).includes(
            "Subagent Transcript (2 visible messages)"
          ),
        () => "Inline subagent transcript did not load via GetSubagentDetail"
      )
      const afterSubagentStrings = collectCustomStrings(rootContainer)
      expect(afterSubagentStrings).toContain("Hide Subagent Transcript")
      expect(afterSubagentStrings).toContain(
        "Confirmed query_only = 1 and zero writer lock contention in subagent."
      )
      expect(findCustomById(rootContainer, "tool-call-sub-tc-read-1")).toBeDefined()

      // ----------------------------------------------------------------------
      // 3) Memories: sync contract fields, file-backed body, archived toggle & Jump to Session
      // ----------------------------------------------------------------------
      fireCustomEvent(findCustomById(rootContainer, "mode-memories-button")!, "press")
      await waitForCondition(
        () => findCustomById(rootContainer, "memory-sync-contract-card") !== undefined,
        () => "Memories sync contract card did not render"
      )

      const activeMemStrings = collectCustomStrings(rootContainer)
      expect(activeMemStrings).toContain("mem-sync-inline")
      expect(activeMemStrings.some((s) => s.startsWith("2026-12-10T12:00:00Z"))).toBe(true)
      expect(activeMemStrings).toContain("null (Active)")
      expect(activeMemStrings).toContain("resolved_from: inline")
      expect(
        activeMemStrings.some((s) =>
          s.includes("Components under `src/app/` depend exclusively on `effect`")
        )
      ).toBe(true)

      // Select file-backed memory -> triggers GetMemoryBody on disk
      fireCustomEvent(
        findCustomById(rootContainer, "memories-list")!,
        "select",
        "mem-file-backed"
      )
      await waitForCondition(
        () => collectCustomStrings(rootContainer).includes("resolved_from: file"),
        () => "File-backed memory markdown body did not resolve from disk"
      )
      expect(
        collectCustomStrings(rootContainer).some((s) => s.includes("# File-Backed WAL Memory"))
      ).toBe(true)

      // Toggle "Include archived" to inspect deleted_at tombstone
      const includeArchivedCheckbox = findCustomById(
        rootContainer,
        "memories-include-archived"
      )!
      expect(String(includeArchivedCheckbox.props.get("title"))).toContain(
        "Include archived (2 active / 1 archived)"
      )
      fireCustomEvent(includeArchivedCheckbox, "change", true)
      await waitForCondition(
        () =>
          (
            findCustomById(rootContainer, "memories-list")?.props.get(
              "rowIDs"
            ) as ReadonlyArray<string> | undefined
          )?.includes("mem-archived-tombstone") === true,
        () => "Archived tombstone memory did not appear after toggling Include archived"
      )

      fireCustomEvent(
        findCustomById(rootContainer, "memories-list")!,
        "select",
        "mem-archived-tombstone"
      )
      await waitForCondition(
        () => collectCustomStrings(rootContainer).includes("Archived (Tombstone)"),
        () => "Tombstone memory detail did not render"
      )
      const tombstoneStrings = collectCustomStrings(rootContainer)
      expect(tombstoneStrings).toContain("mem-archived-tombstone")
      expect(
        tombstoneStrings.some(
          (s) =>
            s.includes("2026-12-10T11:45:00Z") && s.includes("reason: read-only WAL contract")
        )
      ).toBe(true)

      // Click "Jump to Source Session" -> returns to Sessions mode on sess-claude-1
      const jumpBtn = findCustomById(rootContainer, "jump-to-source-session")!
      expect(jumpBtn.props.get("title")).toBe("Jump to Source Session")
      fireCustomEvent(jumpBtn, "press")

      await waitForCondition(
        () =>
          root.model()?.mode === "sessions" &&
          root.model()?.selectedSessionId === "sess-claude-1" &&
          findCustomById(rootContainer, "session-provenance-header") !== undefined,
        () => "Jump to Source Session did not return to linked session"
      )
      expect(collectCustomStrings(rootContainer)).toContain(
        "Claude ADR-0007 canonical timeline port"
      )

      // ----------------------------------------------------------------------
      // 4) Settings & Live FSEvents Refresh: db_path, WAL pragmas, Spotlight, Rebuild, FSEvents
      // ----------------------------------------------------------------------
      fireCustomEvent(findCustomById(rootContainer, "header-settings-button")!, "press")
      await waitForCondition(
        () => findCustomById(rootContainer, "settings-sheet") !== undefined,
        () => "SettingsSheet did not open"
      )

      const sheetNode = findCustomNode(rootContainer, (n) => n.tag === "sheet")!
      expect(sheetNode.parent?.tag).toBe("zStack")
      expect(sheetNode.props.get("isPresented")).toBe(true)

      const resolvedPaths = fixture.resolvePaths()
      const settingsStrings = collectCustomStrings(rootContainer)
      expect(settingsStrings).toContain(resolvedPaths.dbPath)
      expect(settingsStrings).toContain("query_only = 1 (Read-Only)")
      expect(settingsStrings).toContain("wal")
      expect(settingsStrings).toContain("-4096")

      // Toggle .metadata_never_index (SetSpotlightExcluded)
      const markerPath = path.join(resolvedPaths.dataDir, ".metadata_never_index")
      expect(fs.existsSync(markerPath)).toBe(false)
      fireCustomEvent(
        findCustomById(rootContainer, "spotlight-excluded-checkbox")!,
        "change",
        true
      )
      await waitForCondition(
        () =>
          fs.existsSync(markerPath) &&
          findCustomById(rootContainer, "spotlight-excluded-checkbox")?.props.get("checked") ===
            true,
        () => ".metadata_never_index marker was not created by SetSpotlightExcluded"
      )

      // Run "Rebuild Index" (RunBuild)
      fireCustomEvent(findCustomById(rootContainer, "settings-run-build")!, "press")
      await waitForCondition(
        () => {
          const current = collectCustomStrings(rootContainer)
          return (
            getBuildCount() === 1 &&
            current.some((s) => s.includes("Build succeeded in")) &&
            current.includes("Sessions (5)")
          )
        },
        () => "RunBuild and GetFacets invalidation did not complete in SettingsSheet"
      )
      expect(collectCustomStrings(rootContainer)).toContain("Sessions (5)")

      // Close Settings sheet
      fireCustomEvent(findCustomById(rootContainer, "settings-close-button")!, "press")
      await waitForCondition(
        () => sheetNode.props.get("isPresented") === false,
        () => "SettingsSheet did not close"
      )

      // Live FSEvents refresh notification updates mounted tree automatically
      fixture.seedSession({
        id: "sess-fsevents-live",
        source: "codex",
        title: "Live FSEvents WAL append session",
        project: "obelisk-core",
        project_path: resolvedPaths.dataDir,
        started_at: "2026-12-11T01:00:00Z",
        ended_at: "2026-12-11T01:05:00Z",
        message_count: 3
      })
      const nextRev = fixture.notifyDatabaseChange()
      expect(nextRev).toBe(1)

      await waitForCondition(
        () => {
          const current = collectCustomStrings(rootContainer)
          return (
            root.model()?.dbRevision === 1 &&
            current.includes("Live FSEvents WAL append session") &&
            current.includes("Sessions (6)")
          )
        },
        () => "Live database change notification did not refresh mounted catalogue and facets"
      )
      expect(collectCustomStrings(rootContainer)).toContain("Sessions (6)")
      expect(
        (
          findCustomById(rootContainer, "sessions-catalogue-list")?.props.get(
            "rowIDs"
          ) as ReadonlyArray<string>
        )[0]
      ).toBe("sess-fsevents-live")

      // Pure prop vocabulary: zero setAttr calls ever hit the custom host
      expect(getAttrCallCount()).toBe(0)
    })
  })

  describe("Suite C — Shipped Production App.jsbundle + Real effect-swiftui Bridge Execution in node:vm", () => {
    test("Bun.build matches shipped App.jsbundle (< 450 KB) and executes all 4 screens + live FSEvents + __suUnmount in node:vm with zero SwiftUI: throws", async () => {
      // 1) Verify fresh Bun.build production IIFE bundle and shipped App.jsbundle
      const freshBuild = await Bun.build({
        entrypoints: [ENTRY_TS_PATH],
        target: "browser",
        format: "iife",
        conditions: ["production"],
        minify: true
      })
      expect(freshBuild.success).toBe(true)
      expect(freshBuild.logs).toEqual([])
      expect(freshBuild.outputs.length).toBe(1)

      const freshCode = await freshBuild.outputs[0]!.text()
      const freshBytes = Buffer.byteLength(freshCode, "utf8")

      expect(fs.existsSync(SHIPPED_BUNDLE_PATH)).toBe(true)
      const shippedCode = fs.readFileSync(SHIPPED_BUNDLE_PATH, "utf8")
      const shippedBytes = Buffer.byteLength(shippedCode, "utf8")

      expect(shippedBytes).toBeGreaterThan(0)
      expect(shippedBytes).toBeLessThan(450_000)
      expect(freshBytes).toBeLessThan(450_000)
      expect(shippedCode).toBe(freshCode)

      // 2) Execute shipped App.jsbundle inside an isolated node:vm realm with mock JSC bridge
      const { fixture, getBuildCount } = createSeededPortabilityWorkspace(
        (f) => activeFixtures.push(f),
        (d) => tempDirs.push(d)
      )
      const jsc = createMockJavaScriptCoreBridge(fixture)

      const t0 = performance.now()
      vm.runInNewContext(shippedCode, jsc.sandbox, {
        filename: "App.jsbundle",
        timeout: 5_000
      })
      const coldEvalAndMountMs = performance.now() - t0

      expect(typeof jsc.sandbox["__suUnmount"]).toBe("function")
      expect(jsc.bridgeErrors).toEqual([])

      await waitForCondition(
        () => findJscById(jsc.rootNode, "sessions-catalogue-list") !== undefined,
        () =>
          `VM bundle initial catalogue did not render; errors=${JSON.stringify(jsc.bridgeErrors)}`
      )
      const initialRenderLatencyMs = performance.now() - t0

      expect(coldEvalAndMountMs).toBeGreaterThan(0)
      expect(initialRenderLatencyMs).toBeLessThan(1_500)

      // Verify initial Sessions render in JSC tree
      const vmCatalogue = findJscById(jsc.rootNode, "sessions-catalogue-list")!
      expect(JSON.parse(vmCatalogue.props["rowIDs"] ?? "[]")).toEqual([
        "sess-codex-2",
        "sess-claude-tie",
        "sess-claude-1"
      ])
      expect(collectJscStrings(jsc.rootNode)).toContain("SQLite Ready")

      // 3) Sessions -> Session Detail (diffs + subagent expand)
      triggerJscListener(vmCatalogue, "sessions-catalogue-list", "sess-claude-1")
      await waitForCondition(
        () => findJscById(jsc.rootNode, "session-provenance-header") !== undefined,
        () => "VM SessionDetailPane did not render"
      )
      expect(findJscById(jsc.rootNode, "tool-diff-tc-edit-1")).toBeDefined()
      expect(findJscById(jsc.rootNode, "tool-diff-tc-patch-1")).toBeDefined()
      expect(collectJscStrings(jsc.rootNode)).toContain("Structured diff")
      expect(collectJscStrings(jsc.rootNode)).toContain("Unified patch")

      triggerJscListener(
        findJscById(jsc.rootNode, "inspect-subagent-subagent-wal-verifier"),
        "inspect-subagent-subagent-wal-verifier"
      )
      await waitForCondition(
        () =>
          findJscById(jsc.rootNode, "subagent-timeline-subagent-wal-verifier") !== undefined &&
          collectJscStrings(jsc.rootNode).includes(
            "Subagent Transcript (2 visible messages)"
          ),
        () => "VM inline subagent transcript did not render"
      )

      // 4) Memories (sync contract + file-backed body + include archived + jump to session)
      triggerJscListener(
        findJscById(jsc.rootNode, "mode-memories-button"),
        "mode-memories-button"
      )
      await waitForCondition(
        () => findJscById(jsc.rootNode, "memory-sync-contract-card") !== undefined,
        () => "VM MemoriesPane did not render"
      )
      expect(collectJscStrings(jsc.rootNode)).toContain("mem-sync-inline")
      expect(collectJscStrings(jsc.rootNode)).toContain("resolved_from: inline")

      triggerJscListener(
        findJscById(jsc.rootNode, "memories-list"),
        "memories-list",
        "mem-file-backed"
      )
      await waitForCondition(
        () => collectJscStrings(jsc.rootNode).includes("resolved_from: file"),
        () => "VM ReadMemoryBody did not load file-backed markdown"
      )

      triggerJscListener(
        findJscById(jsc.rootNode, "memories-include-archived"),
        "memories-include-archived",
        true
      )
      await waitForCondition(
        () =>
          (
            JSON.parse(
              findJscById(jsc.rootNode, "memories-list")?.props["rowIDs"] ?? "[]"
            ) as string[]
          ).includes("mem-archived-tombstone"),
        () => "VM archived memory did not appear"
      )

      triggerJscListener(
        findJscById(jsc.rootNode, "jump-to-source-session"),
        "jump-to-source-session"
      )
      await waitForCondition(
        () => findJscById(jsc.rootNode, "session-provenance-header") !== undefined,
        () => "VM Jump to Source Session did not return to session detail"
      )

      // 5) Settings <sheet> (isPresented: true, direct child of <zStack>, Spotlight + RunBuild)
      const vmSheet = findJscNode(jsc.rootNode, (n) => n.kind === "sheet")
      expect(vmSheet).toBeDefined()
      expect(vmSheet?.parent?.kind).toBe("zStack")
      expect(vmSheet?.props["isPresented"]).toBe("false")

      triggerJscListener(
        findJscById(jsc.rootNode, "header-settings-button"),
        "header-settings-button"
      )
      await waitForCondition(
        () =>
          vmSheet?.props["isPresented"] === "true" &&
          findJscById(jsc.rootNode, "settings-sheet") !== undefined,
        () => "VM Settings <sheet> did not present"
      )
      expect(collectJscStrings(jsc.rootNode)).toContain(fixture.resolvePaths().dbPath)
      expect(collectJscStrings(jsc.rootNode)).toContain("query_only = 1 (Read-Only)")

      triggerJscListener(
        findJscById(jsc.rootNode, "spotlight-excluded-checkbox"),
        "spotlight-excluded-checkbox",
        true
      )
      await waitForCondition(
        () =>
          fs.existsSync(
            path.join(fixture.resolvePaths().dataDir, ".metadata_never_index")
          ),
        () => "VM SetSpotlightExcluded did not write .metadata_never_index"
      )

      triggerJscListener(
        findJscById(jsc.rootNode, "settings-run-build"),
        "settings-run-build"
      )
      await waitForCondition(
        () => getBuildCount() === 1,
        () => "VM RunBuild did not execute"
      )

      triggerJscListener(
        findJscById(jsc.rootNode, "settings-close-button"),
        "settings-close-button"
      )
      await waitForCondition(
        () => vmSheet?.props["isPresented"] === "false",
        () => "VM Settings <sheet> did not dismiss"
      )

      // 6) Live Obelisk.WaitDatabaseChange notification updates JSC tree
      fixture.seedSession({
        id: "sess-vm-fsevents",
        source: "claude",
        title: "Live JSC VM FSEvents session",
        project: "obelisk-ui",
        project_path: fixture.resolvePaths().dataDir,
        started_at: "2026-12-11T02:00:00Z",
        ended_at: "2026-12-11T02:05:00Z",
        message_count: 1
      })
      fixture.notifyDatabaseChange()

      await waitForCondition(
        () => collectJscStrings(jsc.rootNode).includes("Live JSC VM FSEvents session"),
        () => "VM tree did not refresh after Obelisk.WaitDatabaseChange resolved"
      )

      // Assert zero error fallback boundary or SwiftUI: validation throws across the entire session
      const finalVmStrings = collectJscStrings(jsc.rootNode)
      expect(
        finalVmStrings.some((s) =>
          s.includes("Obelisk UI encountered an unexpected error")
        )
      ).toBe(false)
      expect(finalVmStrings.some((s) => s.includes("SwiftUI:"))).toBe(false)
      expect(jsc.bridgeErrors).toEqual([])
      expect(jsc.serviceCallLog).toContain(OBELISK_SERVICE_NAMES.waitDatabaseChange)

      // 7) Clean __suUnmount() teardown cancels active WaitDatabaseChange fiber
      const unmountFn = jsc.sandbox["__suUnmount"] as () => Promise<void>
      await unmountFn()
      expect(jsc.sandbox["__suUnmount"]).toBeUndefined()
      expect(jsc.activeServiceFibers.size).toBe(0)
      expect(jsc.bridgeErrors).toEqual([])
    })
  })
})
