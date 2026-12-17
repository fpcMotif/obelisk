// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

/**
 * Semantic motion durations, transition utilities, and native spring parameters
 * matching `native/nsh/DESIGN.md`. Every animated class pairs with
 * `motion-reduce:*` overrides so reduced-motion preferences settle in 1 frame.
 */

export const MOTION_MS = {
  instant: 120,
  fast: 180,
  base: 240,
  slow: 320,
} as const;

export type MotionSpeed = keyof typeof MOTION_MS;

export const MOTION_CLASS = {
  instant: "duration-100 ease-out motion-reduce:transition-none",
  fast: "duration-150 ease-out motion-reduce:transition-none",
  base: "duration-200 ease-out motion-reduce:transition-none",
  slow: "duration-300 ease-out motion-reduce:transition-none",
} as const;

export const PRESS_SCALE = {
  button: "active:scale-[0.97] motion-reduce:active:scale-100",
  iconButton: "active:scale-[0.95] motion-reduce:active:scale-100",
} as const;

export const POPUP_MOTION = {
  startingClass: "opacity-0 -translate-y-1",
  endingClass: "opacity-0",
} as const;

/** Critically damped ~180ms native layout spring for `Collapsible` disclosures. */
export const DISCLOSURE_SPRING = {
  stiffness: 380,
  damping: 36,
  mass: 1,
} as const;
