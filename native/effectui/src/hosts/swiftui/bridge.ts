// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Effect from "effect/Effect"
import * as Layer from "effect/Layer"
import { type Bridge, copyText, SwiftUI } from "effect-swiftui"
import { defineNativeService } from "effect-swiftui/service"
import type {
  ActionResult,
  BuildResult,
  CatalogueInput,
  CatalogueResult,
  DatabaseChangeResult,
  FacetsInput,
  FacetsResult,
  MemoriesInput,
  MemoriesResult,
  MemoryBodyInput,
  MemoryBodyResult,
  OpenFileRefInput,
  RevealPathInput,
  SessionRowsInput,
  SessionRowsResult,
  SettingsBootstrap,
  SpotlightInput,
  SpotlightResult,
  SubagentRowsInput,
  SubagentRowsResult,
  WaitDatabaseChangeInput
} from "../../app/schemas.js"
import {
  HostBridgeError,
  OBELISK_SERVICE_NAMES,
  ObeliskHost,
  type ObeliskHostImpl
} from "../../app/services.js"

type EmptyNativeInput = Record<string, never>

const EMPTY_INPUT: EmptyNativeInput = {}

function finiteInt(value: number, fallback: number): number {
  return Number.isFinite(value) ? Math.trunc(value) : fallback
}

function nullableFiniteInt(value: number | null | undefined): number | null {
  if (value === null || value === undefined || !Number.isFinite(value)) {
    return null
  }
  return Math.trunc(value)
}

function nullableString(value: string | null | undefined): string | null {
  if (value === null || value === undefined) {
    return null
  }
  return String(value)
}

function toHostBridgeError(error: unknown): HostBridgeError {
  if (error instanceof HostBridgeError) {
    return error
  }
  if (error instanceof Error) {
    return new HostBridgeError({ message: error.message })
  }
  return new HostBridgeError({ message: String(error) })
}

function mapBridgeErrors<A>(effect: Effect.Effect<A, Error>): Effect.Effect<A, HostBridgeError> {
  return effect.pipe(Effect.mapError(toHostBridgeError))
}

const nativeGetBootstrap = defineNativeService<EmptyNativeInput, SettingsBootstrap>(
  OBELISK_SERVICE_NAMES.getBootstrap
)

const nativeQueryCatalogue = defineNativeService<
  {
    readonly query: string
    readonly source: string
    readonly project: string
    readonly quiet: boolean
    readonly limit: number
    readonly offset: number
  },
  CatalogueResult
>(OBELISK_SERVICE_NAMES.queryCatalogue)

const nativeQueryFacets = defineNativeService<
  {
    readonly source: string
  },
  FacetsResult
>(OBELISK_SERVICE_NAMES.queryFacets)

const nativeQuerySessionRows = defineNativeService<
  {
    readonly sessionId: string
    readonly limit: number | null
  },
  SessionRowsResult
>(OBELISK_SERVICE_NAMES.querySessionRows)

const nativeQuerySubagentRows = defineNativeService<
  {
    readonly agentId: string
  },
  SubagentRowsResult
>(OBELISK_SERVICE_NAMES.querySubagentRows)

const nativeQueryMemories = defineNativeService<
  {
    readonly query: string
    readonly includeArchived: boolean
    readonly limit: number
  },
  MemoriesResult
>(OBELISK_SERVICE_NAMES.queryMemories)

const nativeReadMemoryBody = defineNativeService<
  {
    readonly id: string
  },
  MemoryBodyResult
>(OBELISK_SERVICE_NAMES.readMemoryBody)

const nativeWaitDatabaseChange = defineNativeService<
  {
    readonly sinceRevision: number
  },
  DatabaseChangeResult
>(OBELISK_SERVICE_NAMES.waitDatabaseChange)

const nativeRevealPath = defineNativeService<
  {
    readonly path: string
    readonly sessionId: string | null
  },
  ActionResult
>(OBELISK_SERVICE_NAMES.revealPath)

const nativeOpenFileRef = defineNativeService<
  {
    readonly path: string
    readonly sessionId: string | null
    readonly memoryId: string | null
    readonly line: number | null
    readonly column: number | null
  },
  ActionResult
>(OBELISK_SERVICE_NAMES.openFileRef)

const nativeRunBuild = defineNativeService<EmptyNativeInput, BuildResult>(
  OBELISK_SERVICE_NAMES.runBuild
)

const nativeSetSpotlightExcluded = defineNativeService<
  {
    readonly excluded: boolean
  },
  SpotlightResult
>(OBELISK_SERVICE_NAMES.setSpotlightExcluded)

/**
 * Normalizes every input DTO to strict plain JSON (`null` instead of `undefined`,
 * finite integers) before crossing `effect-swiftui`'s `encodeNativeJSON` bridge.
 */
export function normalizeCatalogueInput(input: CatalogueInput) {
  return {
    query: String(input.query),
    source: String(input.source),
    project: String(input.project),
    quiet: Boolean(input.quiet),
    limit: finiteInt(input.limit, 60),
    offset: finiteInt(input.offset, 0)
  }
}

export function normalizeFacetsInput(input: FacetsInput) {
  return {
    source: String(input.source)
  }
}

export function normalizeSessionRowsInput(input: SessionRowsInput) {
  return {
    sessionId: String(input.sessionId),
    limit: nullableFiniteInt(input.limit)
  }
}

export function normalizeSubagentRowsInput(input: SubagentRowsInput) {
  return {
    agentId: String(input.agentId)
  }
}

export function normalizeMemoriesInput(input: MemoriesInput) {
  return {
    query: String(input.query),
    includeArchived: Boolean(input.includeArchived),
    limit: finiteInt(input.limit, 200)
  }
}

export function normalizeMemoryBodyInput(input: MemoryBodyInput) {
  return {
    id: String(input.id)
  }
}

export function normalizeWaitDatabaseChangeInput(input: WaitDatabaseChangeInput) {
  return {
    sinceRevision: finiteInt(input.sinceRevision, 0)
  }
}

export function normalizeRevealPathInput(input: RevealPathInput) {
  return {
    path: String(input.path),
    sessionId: nullableString(input.sessionId)
  }
}

export function normalizeOpenFileRefInput(input: OpenFileRefInput) {
  return {
    path: String(input.path),
    sessionId: nullableString(input.sessionId),
    memoryId: nullableString(input.memoryId),
    line: nullableFiniteInt(input.line),
    column: nullableFiniteInt(input.column)
  }
}

export function normalizeSpotlightInput(input: SpotlightInput) {
  return {
    excluded: Boolean(input.excluded)
  }
}

export function makeSwiftHostImpl(bridge: Bridge): ObeliskHostImpl {
  return {
    getBootstrap: () => mapBridgeErrors(nativeGetBootstrap(EMPTY_INPUT)),
    queryCatalogue: (input) =>
      mapBridgeErrors(nativeQueryCatalogue(normalizeCatalogueInput(input))),
    queryFacets: (input) =>
      mapBridgeErrors(nativeQueryFacets(normalizeFacetsInput(input))),
    querySessionRows: (input) =>
      mapBridgeErrors(nativeQuerySessionRows(normalizeSessionRowsInput(input))),
    querySubagentRows: (input) =>
      mapBridgeErrors(nativeQuerySubagentRows(normalizeSubagentRowsInput(input))),
    queryMemories: (input) =>
      mapBridgeErrors(nativeQueryMemories(normalizeMemoriesInput(input))),
    readMemoryBody: (input) =>
      mapBridgeErrors(nativeReadMemoryBody(normalizeMemoryBodyInput(input))),
    waitDatabaseChange: (input) =>
      mapBridgeErrors(nativeWaitDatabaseChange(normalizeWaitDatabaseChangeInput(input))),
    revealPath: (input) =>
      mapBridgeErrors(nativeRevealPath(normalizeRevealPathInput(input))),
    openFileRef: (input) =>
      mapBridgeErrors(nativeOpenFileRef(normalizeOpenFileRefInput(input))),
    runBuild: () => mapBridgeErrors(nativeRunBuild(EMPTY_INPUT)),
    setSpotlightExcluded: (input) =>
      mapBridgeErrors(nativeSetSpotlightExcluded(normalizeSpotlightInput(input))),
    copyText: (text) =>
      copyText(String(text)).pipe(Effect.provideService(SwiftUI, bridge))
  }
}

export function makeSwiftHostLayer(bridge: Bridge): Layer.Layer<ObeliskHost> {
  return Layer.succeed(ObeliskHost, makeSwiftHostImpl(bridge))
}
