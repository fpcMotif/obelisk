// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { describe, expect, test } from "bun:test"
import { palette } from "../src/app/styles.js"

type Token = keyof typeof palette

const TEXT_PAIRS: ReadonlyArray<readonly [Token, ReadonlyArray<Token>]> = [
  ["textPrimary", ["canvas", "sidebar", "surface", "elevated", "codeBg", "accentWash", "okWash", "errorWash"]],
  ["textMuted", ["canvas", "sidebar", "surface", "elevated", "codeBg", "accentWash", "okWash", "errorWash"]],
  ["accentInk", ["accentWash"]],
  ["okInk", ["canvas", "sidebar", "surface", "accentWash", "okWash"]],
  ["warnInk", ["warnWash"]],
  ["errorInk", ["canvas", "surface", "codeBg", "errorWash"]],
  ["source1", ["elevated"]]
]

const SOURCE_DOTS: ReadonlyArray<Token> = ["source1", "source2", "source3", "source4", "source5", "source6"]

function luminance(hex: string): number {
  const channels = [1, 3, 5].map((offset) => {
    const value = Number.parseInt(hex.slice(offset, offset + 2), 16) / 255
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * channels[0]! + 0.7152 * channels[1]! + 0.0722 * channels[2]!
}

function contrast(a: string, b: string): number {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x) as [number, number]
  return (hi + 0.05) / (lo + 0.05)
}

describe.each(["light", "dark"] as const)("palette contrast (%s)", (mode) => {
  test("text meets WCAG AA on every background it is drawn on", () => {
    const failures = TEXT_PAIRS.flatMap(([ink, backgrounds]) =>
      backgrounds
        .map((bg) => ({ ink, bg, ratio: contrast(palette[ink][mode], palette[bg][mode]) }))
        .filter(({ ratio }) => ratio < 4.5)
    )
    expect(failures).toEqual([])
  })

  test("white labels meet WCAG AA on the filled accent button", () => {
    expect(contrast("#FFFFFF", palette.accentFill[mode])).toBeGreaterThanOrEqual(4.5)
  })

  test("source dots stay distinguishable from row backgrounds", () => {
    for (const dot of SOURCE_DOTS) {
      expect(contrast(palette[dot][mode], palette.canvas[mode])).toBeGreaterThanOrEqual(3)
      expect(contrast(palette[dot][mode], palette.accentWash[mode])).toBeGreaterThanOrEqual(3)
    }
  })
})
