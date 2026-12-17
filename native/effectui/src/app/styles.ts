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
  canvas: { light: "#F5F6F8", dark: "#131519" },
  surface: { light: "#FFFFFF", dark: "#1A1D24" },
  surfaceMuted: { light: "#EEF0F4", dark: "#21252E" },
  surfaceElevated: { light: "#F9FAFC", dark: "#242934" },
  hairline: { light: "#D7DCE5", dark: "#2E3442" },
  hairlineStrong: { light: "#B8C0CF", dark: "#3E4658" },

  accentInk: { light: "#184A8C", dark: "#8FC0FF" },
  accentWash: { light: "#E4EEFC", dark: "#1E314D" },
  accentBorder: { light: "#B8D2F7", dark: "#2E4B75" },

  okInk: { light: "#145A34", dark: "#7EE2A8" },
  okWash: { light: "#E4F5EC", dark: "#183626" },
  okBorder: { light: "#B4E2C8", dark: "#27583D" },

  warnInk: { light: "#784308", dark: "#F5C276" },
  warnWash: { light: "#FCF1E1", dark: "#3B2B17" },
  warnBorder: { light: "#EDD1A7", dark: "#5E4523" },

  errorInk: { light: "#8A1C22", dark: "#FFA4A9" },
  errorWash: { light: "#FCE8E9", dark: "#3D1D21" },
  errorBorder: { light: "#F2BCC0", dark: "#662F35" },

  metaInk: { light: "#475161", dark: "#B4BECE" },
  metaWash: { light: "#EBEEF3", dark: "#262B36" },
  metaBorder: { light: "#CFD6E2", dark: "#383F4F" },

  skillInk: { light: "#522D8A", dark: "#CEB3FF" },
  skillWash: { light: "#EFE8FC", dark: "#2D2145" },
  skillBorder: { light: "#D5C3F7", dark: "#4A3670" },

  diffAddWash: { light: "#E6F6EC", dark: "#163022" },
  diffAddInk: { light: "#135531", dark: "#8CE8B1" },
  diffDelWash: { light: "#FCEBEC", dark: "#361A1E" },
  diffDelInk: { light: "#8A1C22", dark: "#FFA4A9" },
  diffHeaderWash: { light: "#EAEFF7", dark: "#212836" },
  diffHeaderInk: { light: "#334769", dark: "#9EB7E5" },
  diffContextWash: { light: "#FAFBFD", dark: "#171A20" }
} as const satisfies Record<string, PortableColor>

export interface ObeliskStyles {
  readonly rootZStack: ZStackStyle
  readonly appShell: StackStyle
  readonly headerBar: RowStyle
  readonly headerCluster: RowStyle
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
  readonly neutralButton: TintableStyle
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
    fill: palette.surface
  },
  headerCluster: {
    spacing: 8,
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
    fill: palette.surface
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
    fill: palette.surfaceMuted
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
    fill: palette.surfaceMuted
  },

  bannerOk: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.okWash,
    border: { color: palette.okBorder, width: 1 }
  },
  bannerError: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.errorWash,
    border: { color: palette.errorBorder, width: 1 }
  },
  bannerInfo: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.accentWash,
    border: { color: palette.accentBorder, width: 1 }
  },
  bannerWarn: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 8, bottom: 8, leading: 14, trailing: 14 },
    fill: palette.warnWash,
    border: { color: palette.warnBorder, width: 1 }
  },

  sessionCard: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.surface,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  sessionCardSelected: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.accentWash,
    cornerRadius: 8,
    border: { color: palette.accentBorder, width: 1 }
  },
  ftsSnippetBox: {
    spacing: 3,
    alignment: "leading",
    maxWidth: "fill",
    padding: 6,
    fill: palette.surfaceMuted,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },

  provenanceHeader: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 14,
    fill: palette.surface
  },
  summaryBox: {
    maxWidth: "fill",
    padding: { top: 6, bottom: 6, leading: 14, trailing: 14 },
    fill: palette.surfaceMuted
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
    border: { color: palette.accentBorder, width: 1 }
  },
  messageCardAssistant: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 12,
    fill: palette.surface,
    cornerRadius: 10,
    border: { color: palette.hairline, width: 1 }
  },
  messageCardMeta: {
    spacing: 6,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.metaWash,
    cornerRadius: 8,
    border: { color: palette.metaBorder, width: 1 }
  },
  messageHeaderRow: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill"
  },
  evidenceBox: {
    maxWidth: "fill",
    fill: palette.surfaceElevated,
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
    fill: palette.surfaceMuted,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },
  subagentCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.accentWash,
    cornerRadius: 8,
    border: { color: palette.accentBorder, width: 1 }
  },
  workflowCard: {
    spacing: 8,
    alignment: "leading",
    maxWidth: "fill",
    padding: 10,
    fill: palette.surfaceMuted,
    cornerRadius: 8,
    border: { color: palette.hairlineStrong, width: 1 }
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
    fill: palette.surface,
    cornerRadius: 6,
    border: { color: palette.hairline, width: 1 }
  },
  diffHeaderBar: {
    spacing: 8,
    alignment: "center",
    maxWidth: "fill",
    padding: { top: 4, bottom: 4, leading: 8, trailing: 8 },
    fill: palette.diffHeaderWash,
    cornerRadius: 4
  },
  diffRowAdd: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.diffAddWash
  },
  diffRowDel: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.diffDelWash
  },
  diffRowHeader: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 3, bottom: 3, leading: 6, trailing: 6 },
    fill: palette.diffHeaderWash
  },
  diffRowContext: {
    spacing: 6,
    alignment: "top",
    maxWidth: "fill",
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    fill: palette.diffContextWash
  },
  diffLineNumber: {
    width: 38,
    frameAlignment: "trailing",
    textStyle: "caption2",
    foreground: "secondary"
  },
  diffPrefixAdd: {
    width: 14,
    textStyle: "caption",
    foreground: palette.diffAddInk
  },
  diffPrefixDel: {
    width: 14,
    textStyle: "caption",
    foreground: palette.diffDelInk
  },
  diffPrefixNeutral: {
    width: 14,
    textStyle: "caption",
    foreground: "secondary"
  },
  diffCodeAdd: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.diffAddInk
  },
  diffCodeDel: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.diffDelInk
  },
  diffCodeHeader: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: palette.diffHeaderInk
  },
  diffCodeContext: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "caption",
    foreground: "primary"
  },

  memoryCard: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.surface,
    cornerRadius: 8,
    border: { color: palette.hairline, width: 1 }
  },
  memoryCardSelected: {
    spacing: 5,
    alignment: "leading",
    maxWidth: "fill",
    padding: 8,
    fill: palette.accentWash,
    cornerRadius: 8,
    border: { color: palette.accentBorder, width: 1 }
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
    foreground: "secondary"
  },
  contractValueLabel: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "callout",
    foreground: "primary"
  },

  sheetContainer: {
    spacing: 14,
    alignment: "leading",
    minWidth: 580,
    idealWidth: 660,
    maxWidth: 760,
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
    foreground: "primary"
  },
  paneTitle: {
    textStyle: "title3",
    foreground: "primary"
  },
  cardTitle: {
    textStyle: "headline",
    foreground: "primary"
  },
  sectionHeading: {
    textStyle: "subheadline",
    foreground: "primary"
  },
  bodyText: {
    textStyle: "body",
    foreground: "primary"
  },
  mutedText: {
    textStyle: "callout",
    foreground: "secondary"
  },
  captionText: {
    textStyle: "caption",
    foreground: "secondary"
  },
  monoCaption: {
    textStyle: "caption",
    foreground: "secondary"
  },
  monoBody: {
    textStyle: "callout",
    foreground: "primary"
  },
  markdownBody: {
    maxWidth: "fill",
    frameAlignment: "leading",
    textStyle: "body",
    foreground: "primary"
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
    cornerRadius: 5,
    border: { color: palette.accentBorder, width: 1 }
  },
  pillOk: {
    textStyle: "caption",
    foreground: palette.okInk,
    fill: palette.okWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5,
    border: { color: palette.okBorder, width: 1 }
  },
  pillWarn: {
    textStyle: "caption",
    foreground: palette.warnInk,
    fill: palette.warnWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5,
    border: { color: palette.warnBorder, width: 1 }
  },
  pillError: {
    textStyle: "caption",
    foreground: palette.errorInk,
    fill: palette.errorWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5,
    border: { color: palette.errorBorder, width: 1 }
  },
  pillNeutral: {
    textStyle: "caption",
    foreground: palette.metaInk,
    fill: palette.metaWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5,
    border: { color: palette.metaBorder, width: 1 }
  },
  pillSkill: {
    textStyle: "caption",
    foreground: palette.skillInk,
    fill: palette.skillWash,
    padding: { top: 2, bottom: 2, leading: 6, trailing: 6 },
    cornerRadius: 5,
    border: { color: palette.skillBorder, width: 1 }
  },

  accentButton: {
    tint: palette.accentInk
  },
  neutralButton: {
    tint: palette.metaInk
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
