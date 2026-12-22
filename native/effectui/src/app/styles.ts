// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Cause from "effect/Cause"
import * as Option from "effect/Option"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import type {
  BaseBoxStyle,
  PortableColor,
  RowStyle,
  StackStyle,
  TextElementStyle,
  TintableStyle,
  ZStackStyle
} from "./vocabulary.js"

/**
 * Calm, exact, auditable design tokens for Obelisk Stage 1.
 *
 * Every hex color conforms to `^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$` and maintains
 * WCAG AA contrast in both light and dark appearances. State cues pair color
 * tokens with explicit text and symbol labels so meaning never relies on color
 * alone (`PRODUCT.md`).
 */
export const palette = {
  canvas: { light: "#F4F1EA", dark: "#0B0B0B" },
  sidebar: { light: "#EAE6DD", dark: "#121212" },
  surface: { light: "#FAF8F4", dark: "#171717" },
  elevated: { light: "#E1DCD1", dark: "#212121" },
  codeBg: { light: "#ECE8DF", dark: "#070707" },
  hairline: { light: "#D2CCC0", dark: "#282828" },

  textPrimary: { light: "#181715", dark: "#ECECEC" },
  textMuted: { light: "#59554E", dark: "#949494" },

  accentInk: { light: "#9E2A2B", dark: "#E07B58" },
  accentFill: { light: "#9E2A2B", dark: "#B4512F" },
  accentWash: { light: "#EFE2DF", dark: "#221713" },

  okInk: { light: "#1B6535", dark: "#4ADE80" },
  okWash: { light: "#E1EFE4", dark: "#10261A" },

  warnInk: { light: "#8A4B06", dark: "#FBBF24" },
  warnWash: { light: "#F3E7CC", dark: "#261E0F" },

  errorInk: { light: "#9E2A2B", dark: "#F87171" },
  errorWash: { light: "#F4E2E1", dark: "#2C1418" },

  source1: { light: "#6D28D9", dark: "#A78BFA" },
  source2: { light: "#0369A1", dark: "#38BDF8" },
  source3: { light: "#047857", dark: "#34D399" },
  source4: { light: "#B45309", dark: "#FBBF24" },
  source5: { light: "#BE185D", dark: "#F472B6" },
  source6: { light: "#4338CA", dark: "#818CF8" }
} as const satisfies Record<string, PortableColor>

export interface ObeliskStyles {
  readonly rootZStack: ZStackStyle
  readonly appShell: StackStyle
  readonly headerBar: RowStyle
  readonly headerCluster: RowStyle
  readonly sourceTag: RowStyle
  readonly workspaceSplit: RowStyle
  readonly sidebarPane: StackStyle
  readonly detailPane: StackStyle
  readonly filterToolbar: StackStyle
  readonly searchBox: RowStyle
  readonly searchInput: BaseBoxStyle
  readonly filterChipRow: RowStyle
  readonly horizontalScroll: BaseBoxStyle
  readonly fullList: BaseBoxStyle
  readonly fullScroll: BaseBoxStyle
  readonly footerBar: RowStyle

  readonly bannerOk: RowStyle
  readonly bannerError: RowStyle
  readonly bannerInfo: RowStyle
  readonly bannerWarn: RowStyle

  readonly sessionCard: StackStyle
  readonly sessionCardSelected: StackStyle
  readonly ftsSnippetBox: StackStyle

  readonly provenanceHeader: StackStyle
  readonly summaryBox: BaseBoxStyle
  readonly summaryInner: StackStyle
  readonly messageCardUser: StackStyle
  readonly messageCardAssistant: StackStyle
  readonly messageCardMeta: StackStyle
  readonly messageHeaderRow: RowStyle
  readonly evidenceBox: BaseBoxStyle
  readonly evidenceInner: StackStyle
  readonly codeSurface: StackStyle
  readonly subagentCard: StackStyle
  readonly workflowCard: StackStyle
  readonly workflowAgentRow: RowStyle

  readonly diffContainer: StackStyle
  readonly diffHeaderBar: RowStyle
  readonly diffRowAdd: RowStyle
  readonly diffRowDel: RowStyle
  readonly diffRowHeader: RowStyle
  readonly diffRowContext: RowStyle
  readonly diffLineNumber: TextElementStyle
  readonly diffPrefixAdd: TextElementStyle
  readonly diffPrefixDel: TextElementStyle
  readonly diffPrefixNeutral: TextElementStyle
  readonly diffCodeAdd: TextElementStyle
  readonly diffCodeDel: TextElementStyle
  readonly diffCodeHeader: TextElementStyle
  readonly diffCodeContext: TextElementStyle

  readonly memoryCard: StackStyle
  readonly memoryCardSelected: StackStyle
  readonly memoryDetailContent: StackStyle
  readonly contractGridCard: StackStyle
  readonly contractFieldRow: RowStyle
  readonly contractKeyLabel: TextElementStyle
  readonly contractValueLabel: TextElementStyle

  readonly sheetContainer: StackStyle
  readonly sheetSectionCard: StackStyle
  readonly sheetRow: RowStyle

  readonly emptyState: StackStyle
  readonly appTitle: TextElementStyle
  readonly paneTitle: TextElementStyle
  readonly cardTitle: TextElementStyle
  readonly sectionHeading: TextElementStyle
  readonly bodyText: TextElementStyle
  readonly mutedText: TextElementStyle
  readonly captionText: TextElementStyle
  readonly monoCaption: TextElementStyle
  readonly monoBody: TextElementStyle
  readonly markdownBody: TextElementStyle
  readonly errorText: TextElementStyle
  readonly warnText: TextElementStyle
  readonly okText: TextElementStyle

  readonly pillAccent: TextElementStyle
  readonly pillOk: TextElementStyle
  readonly pillWarn: TextElementStyle
  readonly pillError: TextElementStyle
  readonly pillNeutral: TextElementStyle
  readonly pillSkill: TextElementStyle

  readonly accentButton: TintableStyle
  readonly quietButton: TintableStyle
  readonly filterButton: TintableStyle
  readonly filterButtonSelected: TintableStyle
}

export const styles: ObeliskStyles = {
  rootZStack: {
    alignment: "top",
    maxWidth: "fill",
    maxHeight: "fill",
    fill: palette.canvas
  },
  appShell: {
    spacing: 0,
    alignment: "leading",
    maxWidth: "fill",
    maxHeight: "fill"
  },
  headerBar: {
    spacing: 10,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 10, bottom: 10, leading: 14, trailing: 14 },
    fill: palette.sidebar
  },
  headerCluster: {
    spacing: 8,
    alignment: "center"
  },
  sourceTag: {
    spacing: 5,
    alignment: "center"
  },
  workspaceSplit: {
    spacing: 0,
    alignment: "top",
    maxWidth: "fill",
    maxHeight: "fill"
  },
  sidebarPane: {
    spacing: 0,
    alignment: "leading",
    minWidth: 320,
    idealWidth: 360,
    maxWidth: 420,
    maxHeight: "fill",
    fill: palette.canvas
  },
  detailPane: {
    spacing: 0,
    alignment: "leading",
    maxWidth: "fill",
    maxHeight: "fill",
    fill: palette.canvas
  },
  filterToolbar: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.sidebar
  },
  searchBox: {
    spacing: 6,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 6, bottom: 6, leading: 8, trailing: 8 },
    fill: palette.surface,
    cornerRadius: 7,
    border: { color: palette.hairline, width: 1 }
  },
  searchInput: {
    maxWidth: "fill"
  },
  filterChipRow: {
    spacing: 6,
    alignment: "center"
  },
  horizontalScroll: {
    maxWidth: "fill"
  },
  fullList: {
    maxWidth: "fill",
    maxHeight: "fill"
  },
  fullScroll: {
    maxWidth: "fill",
    maxHeight: "fill"
  },
  footerBar: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 12, trailing: 12 },
    fill: palette.sidebar
  },

  bannerOk: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.okWash,
    border: { color: palette.hairline, width: 1 }
  },
  bannerError: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.errorWash,
    border: { color: palette.hairline, width: 1 }
  },
  bannerInfo: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.elevated,
    border: { color: palette.hairline, width: 1 }
  },
  bannerWarn: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.warnWash,
    border: { color: palette.hairline, width: 1 }
  },

  sessionCard: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.canvas,
    cornerRadius: 8
  },
  sessionCardSelected: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.accentWash,
    cornerRadius: 8
  },
  ftsSnippetBox: {
    spacing: 3,
    alignment: "leading",
    maxWidth: "fill",
    padding: 6,
    fill: palette.codeBg,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },

  provenanceHeader: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 14,
    fill: palette.canvas
  },
  summaryBox: {
    maxWidth: "fill",
    padding: { top: 6, bottom: 6, leading: 14, trailing: 14 },
    fill: palette.sidebar
  },
  summaryInner: {
    spacing: 6,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.surface,
    cornerRadius: 7,
    border: { color: palette.hairline, width: 1 }
  },
  messageCardUser: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 12,
    fill: palette.surface,
    cornerRadius: 10,
    border: { color: palette.hairline, width: 1 }
  },
  messageCardAssistant: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 12,
    fill: palette.canvas,
    cornerRadius: 10,
    border: { color: palette.hairline, width: 1 }
  },
  messageCardMeta: {
    spacing: 6,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.sidebar,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  messageHeaderRow: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill"
  },
  evidenceBox: {
    maxWidth: "fill",
    fill: palette.surface,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  evidenceInner: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8
  },
  codeSurface: {
    spacing: 6,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.codeBg,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },
  subagentCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.sidebar,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  workflowCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.sidebar,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  workflowAgentRow: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 4, bottom: 4, leading: 6, trailing: 6 },
    fill: palette.surface,
    cornerRadius: 5,
    border: { color: palette.hairline, width: 1 }
  },

  diffContainer: {
    spacing: 1,
    alignment: "leading",
    maxWidth: "fill",
    padding: 4,
    fill: palette.codeBg,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },
  diffHeaderBar: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 4, bottom: 4, leading: 8, trailing: 8 },
    fill: palette.sidebar,
    cornerRadius: 4
  },
  diffRowAdd: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.okWash
  },
  diffRowDel: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.errorWash
  },
  diffRowHeader: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 3, bottom: 3, leading: 6, trailing: 6 },
    fill: palette.sidebar
  },
  diffRowContext: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.codeBg
  },
  diffLineNumber: {
    width: 38,
    frameAlignment: "trailing",
    textStyle: "caption2",
    foreground: palette.textMuted
  },
  diffPrefixAdd: {
    width: 14,
    textStyle: "caption",
    foreground: palette.okInk
  },
  diffPrefixDel: {
    width: 14,
    textStyle: "caption",
    foreground: palette.errorInk
  },
  diffPrefixNeutral: {
    width: 14,
    textStyle: "caption",
    foreground: palette.textMuted
  },
  diffCodeAdd: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.textPrimary
  },
  diffCodeDel: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.textPrimary
  },
  diffCodeHeader: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.textMuted
  },
  diffCodeContext: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.textPrimary
  },

  memoryCard: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.canvas,
    cornerRadius: 8
  },
  memoryCardSelected: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.accentWash,
    cornerRadius: 8
  },
  memoryDetailContent: {
    spacing: 14,
    alignment: "leading",
    maxWidth: "fill",
    padding: 16
  },
  contractGridCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 12,
    fill: palette.surface,
    cornerRadius: 10,
    border: { color: palette.hairline, width: 1 }
  },
  contractFieldRow: {
    spacing: 10,
    alignment: "center",
    maxWidth: "fill"
  },
  contractKeyLabel: {
    width: 128,
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.textMuted
  },
  contractValueLabel: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "callout",
    foreground: palette.textPrimary
  },

  sheetContainer: {
    spacing: 14,
    alignment: "leading",
    width: 660,
    height: 480,
    padding: 20,
    fill: palette.canvas
  },
  sheetSectionCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 12,
    fill: palette.surface,
    cornerRadius: 10,
    border: { color: palette.hairline, width: 1 }
  },
  sheetRow: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill"
  },

  emptyState: {
    spacing: 10,
    alignment: "center",
    maxWidth: "fill",
    maxHeight: "fill",
    padding: 28
  },
  appTitle: {
    textStyle: "headline",
    foreground: palette.textPrimary
  },
  paneTitle: {
    textStyle: "title3",
    foreground: palette.textPrimary
  },
  cardTitle: {
    textStyle: "headline",
    foreground: palette.textPrimary
  },
  sectionHeading: {
    textStyle: "subheadline",
    foreground: palette.textPrimary
  },
  bodyText: {
    textStyle: "body",
    foreground: palette.textPrimary
  },
  mutedText: {
    textStyle: "callout",
    foreground: palette.textMuted
  },
  captionText: {
    textStyle: "caption",
    foreground: palette.textMuted
  },
  monoCaption: {
    textStyle: "caption",
    foreground: palette.textMuted
  },
  monoBody: {
    textStyle: "callout",
    foreground: palette.textPrimary
  },
  markdownBody: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "body",
    foreground: palette.textPrimary
  },
  errorText: {
    textStyle: "callout",
    foreground: palette.errorInk
  },
  warnText: {
    textStyle: "callout",
    foreground: palette.warnInk
  },
  okText: {
    textStyle: "callout",
    foreground: palette.okInk
  },

  pillAccent: {
    textStyle: "caption",
    foreground: palette.accentInk,
    fill: palette.accentWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5
  },
  pillOk: {
    textStyle: "caption",
    foreground: palette.okInk
  },
  pillWarn: {
    textStyle: "caption",
    foreground: palette.warnInk,
    fill: palette.warnWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5
  },
  pillError: {
    textStyle: "caption",
    foreground: palette.errorInk,
    fill: palette.errorWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5
  },
  pillNeutral: {
    textStyle: "caption",
    foreground: palette.textMuted,
    fill: palette.elevated,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5
  },
  pillSkill: {
    textStyle: "caption",
    foreground: palette.source1,
    fill: palette.elevated,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5
  },

  accentButton: {
    tint: palette.accentFill
  },
  quietButton: {
    tint: palette.textMuted
  },
  filterButton: {
    tint: palette.textMuted,
    padding: { top: 3, bottom: 3, leading: 8, trailing: 8 }
  },
  filterButtonSelected: {
    tint: palette.textPrimary,
    padding: { top: 3, bottom: 3, leading: 8, trailing: 8 },
    fill: palette.elevated,
    cornerRadius: 6
  }
}

const SOURCE_COLORS: Readonly<Record<string, PortableColor>> = {
  claude: palette.source1,
  codex: palette.source2,
  kiro: palette.source3,
  omp: palette.source4,
  pi: palette.source5
}

export function sourceDotStyle(source: string): BaseBoxStyle {
  return {
    width: 7,
    height: 7,
    cornerRadius: 3.5,
    fill: SOURCE_COLORS[source] ?? palette.source6
  }
}

const LONE_SURROGATE_RE = /[\uD800-\uDFFF]/gu

/**
 * Normalizes an arbitrary string into a valid, non-empty NFC page/row ID
 * accepted by `effect-swiftui` `<list>` `rowIDs` and `<tabView>` `tabs`.
 */
export function normalizePageId(raw: string, fallback: string): string {
  const cleaned = raw.replace(LONE_SURROGATE_RE, "").normalize("NFC")
  if (cleaned.length > 0) return cleaned
  const safeFallback = fallback.replace(LONE_SURROGATE_RE, "").normalize("NFC")
  return safeFallback.length > 0 ? safeFallback : "item"
}

/**
 * Produces distinct, non-empty NFC-normalized row IDs paired 1:1 with items,
 * plus a reverse lookup map back to the original item ID.
 */
export function buildRowIdTable(
  rawIds: ReadonlyArray<string>,
  prefix: string
): {
  readonly rowIds: ReadonlyArray<string>
  readonly toOriginalId: ReadonlyMap<string, string>
  readonly toRowId: ReadonlyMap<string, string>
} {
  const used = new Set<string>()
  const rowIds: Array<string> = []
  const toOriginalId = new Map<string, string>()
  const toRowId = new Map<string, string>()

  for (let i = 0; i < rawIds.length; i++) {
    const original = rawIds[i] ?? ""
    let candidate = normalizePageId(original, `${prefix}-${i}`)
    if (used.has(candidate)) {
      let suffix = 2
      while (used.has(`${candidate}#${suffix}`)) {
        suffix += 1
      }
      candidate = `${candidate}#${suffix}`
    }
    used.add(candidate)
    rowIds.push(candidate)
    toOriginalId.set(candidate, original)
    if (!toRowId.has(original)) {
      toRowId.set(original, candidate)
    }
  }

  return { rowIds, toOriginalId, toRowId }
}

/**
 * Guarantees `selection` passed to `h.list` is either `undefined` or a valid
 * non-empty NFC string present in `rowIds` (never `""`).
 */
export function resolveListSelection(
  selectedOriginalId: string | null | undefined,
  toRowId: ReadonlyMap<string, string>
): string | undefined {
  if (selectedOriginalId === null || selectedOriginalId === undefined || selectedOriginalId.length === 0) {
    return undefined
  }
  return toRowId.get(selectedOriginalId)
}

export function basenameOfPath(rawPath: string | null | undefined): string {
  if (!rawPath) return ""
  const trimmed = rawPath.replace(/[\\/]+$/, "")
  const idx = Math.max(trimmed.lastIndexOf("/"), trimmed.lastIndexOf("\\"))
  return idx >= 0 ? trimmed.slice(idx + 1) : trimmed
}

export function formatTimestamp(iso: string | null | undefined): string {
  if (!iso || iso.trim().length === 0) return "—"
  const trimmed = iso.trim()
  if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(trimmed)) {
    return `${trimmed.slice(0, 10)} ${trimmed.slice(11, 16)}`
  }
  return trimmed
}

export function formatDurationMs(durationMs: number | null | undefined): string {
  if (durationMs === null || durationMs === undefined || !Number.isFinite(durationMs) || durationMs < 0) {
    return "—"
  }
  if (durationMs < 1000) return `${Math.round(durationMs)} ms`
  const seconds = durationMs / 1000
  if (seconds < 60) return `${seconds.toFixed(1)} s`
  const mins = Math.floor(seconds / 60)
  const remSec = Math.round(seconds % 60)
  return `${mins}m ${remSec}s`
}

export function formatBytes(bytes: number | null | undefined): string {
  if (bytes === null || bytes === undefined || !Number.isFinite(bytes) || bytes <= 0) {
    return "0 B"
  }
  if (bytes < 1024) return `${Math.round(bytes)} B`
  const kb = bytes / 1024
  if (kb < 1024) return `${kb.toFixed(1)} KB`
  const mb = kb / 1024
  if (mb < 1024) return `${mb.toFixed(1)} MB`
  const gb = mb / 1024
  return `${gb.toFixed(2)} GB`
}

export function formatTokenPair(
  inputTokens: number | null | undefined,
  outputTokens: number | null | undefined
): string | null {
  const hasIn = inputTokens !== null && inputTokens !== undefined && Number.isFinite(inputTokens)
  const hasOut = outputTokens !== null && outputTokens !== undefined && Number.isFinite(outputTokens)
  if (!hasIn && !hasOut) return null
  const fmt = (n: number): string => (n >= 1000 ? `${(n / 1000).toFixed(1)}k` : String(Math.round(n)))
  const inPart = hasIn ? `${fmt(inputTokens)} in` : "0 in"
  const outPart = hasOut ? `${fmt(outputTokens)} out` : "0 out"
  return `${inPart} / ${outPart} tok`
}

export function formatFailureMessage<A, E>(
  failure: AsyncResult.Failure<A, E>,
  extractTyped?: (error: E) => string
): string {
  const firstError = AsyncResult.error(failure)
  if (Option.isSome(firstError)) {
    const err = firstError.value
    if (extractTyped) return extractTyped(err)
    if (typeof err === "object" && err !== null && "message" in err && typeof err.message === "string") {
      return err.message
    }
    return String(err)
  }
  return Cause.pretty(failure.cause)
}
