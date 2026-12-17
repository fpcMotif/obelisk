// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { Canvas, Path2D, platform, Text, token } from "nsh";

export type IconName =
  | "search"
  | "x"
  | "chevron-right"
  | "chevron-down"
  | "arrow-left"
  | "arrow-up"
  | "arrow-down"
  | "database"
  | "terminal"
  | "file-code"
  | "git-branch"
  | "cpu"
  | "layers"
  | "sparkles"
  | "book-open"
  | "settings"
  | "refresh"
  | "check"
  | "alert-triangle"
  | "copy"
  | "folder"
  | "shield"
  | "play"
  | "clock"
  | "eye"
  | "code"
  | "external";

export type IconTone =
  | "default"
  | "muted"
  | "primary"
  | "on-primary"
  | "ok"
  | "warn"
  | "danger"
  | "info";

export interface IconProps {
  name: IconName;
  size?: number;
  strokeWidth?: number;
  tone?: IconTone;
  class?: string;
  testID?: string;
}

const ICON_SVG_PATHS: Readonly<Record<IconName, readonly string[]>> = {
  search: [
    "M19 11A8 8 0 1 1 3 11A8 8 0 1 1 19 11Z",
    "M21 21L16.65 16.65",
  ],
  x: [
    "M18 6L6 18",
    "M6 6L18 18",
  ],
  "chevron-right": ["M9 18L15 12L9 6"],
  "chevron-down": ["M6 9L12 15L18 9"],
  "arrow-left": [
    "M19 12H5",
    "M12 19L5 12L12 5",
  ],
  "arrow-up": [
    "M12 19V5",
    "M5 12L12 5L19 12",
  ],
  "arrow-down": [
    "M12 5V19",
    "M19 12L12 19L5 12",
  ],
  database: [
    "M21 5A9 3 0 1 1 3 5A9 3 0 1 1 21 5Z",
    "M3 12A9 3 0 0 0 21 12",
    "M3 5V19A9 3 0 0 0 21 19V5",
  ],
  terminal: [
    "M4 17L10 11L4 5",
    "M12 19H20",
  ],
  "file-code": [
    "M14 2H6A2 2 0 0 0 4 4V20A2 2 0 0 0 6 22H18A2 2 0 0 0 20 20V8Z",
    "M14 2V8H20",
    "M10 13L8 15L10 17",
    "M14 13L16 15L14 17",
  ],
  "git-branch": [
    "M6 3V15",
    "M21 6A3 3 0 1 1 15 6A3 3 0 1 1 21 6Z",
    "M9 18A3 3 0 1 1 3 18A3 3 0 1 1 9 18Z",
    "M18 9A9 9 0 0 1 9 18",
  ],
  cpu: [
    "M6 4H18A2 2 0 0 1 20 6V18A2 2 0 0 1 18 20H6A2 2 0 0 1 4 18V6A2 2 0 0 1 6 4Z",
    "M9 9H15V15H9Z",
    "M9 2V4",
    "M15 2V4",
    "M9 20V22",
    "M15 20V22",
    "M20 9H22",
    "M20 14H22",
    "M2 9H4",
    "M2 14H4",
  ],
  layers: [
    "M12 2L2 7L12 12L22 7L12 2Z",
    "M2 12L12 17L22 12",
    "M2 17L12 22L22 17",
  ],
  sparkles: [
    "M12 3L13.9 8.1L19 10L13.9 11.9L12 17L10.1 11.9L5 10L10.1 8.1L12 3Z",
    "M19 3V7",
    "M17 5H21",
    "M5 17V21",
    "M3 19H7",
  ],
  "book-open": [
    "M2 3H8A4 4 0 0 1 12 7V21A3 3 0 0 0 9 18H2Z",
    "M22 3H16A4 4 0 0 0 12 7V21A3 3 0 0 1 15 18H22Z",
  ],
  settings: [
    "M15 12A3 3 0 1 1 9 12A3 3 0 1 1 15 12Z",
    "M19 12A7 7 0 1 1 5 12A7 7 0 1 1 19 12Z",
    "M12 2V4",
    "M12 20V22",
    "M4.93 4.93L6.34 6.34",
    "M17.66 17.66L19.07 19.07",
    "M2 12H4",
    "M20 12H22",
    "M4.93 19.07L6.34 17.66",
    "M17.66 6.34L19.07 4.93",
  ],
  refresh: [
    "M3 12A9 9 0 0 1 18.36 5.64L21 8",
    "M21 3V8H16",
    "M21 12A9 9 0 0 1 5.64 18.36L3 16",
    "M3 21V16H8",
  ],
  check: ["M20 6L9 17L4 12"],
  "alert-triangle": [
    "M10.29 3.86L1.82 18A2 2 0 0 0 3.53 21H20.47A2 2 0 0 0 22.18 18L13.71 3.86A2 2 0 0 0 10.29 3.86Z",
    "M12 9V13",
    "M12 17H12.01",
  ],
  copy: [
    "M10 9H20A2 2 0 0 1 22 11V20A2 2 0 0 1 20 22H10A2 2 0 0 1 8 20V11A2 2 0 0 1 10 9Z",
    "M4 15A2 2 0 0 1 2 13V4A2 2 0 0 1 4 2H13A2 2 0 0 1 15 4",
  ],
  folder: [
    "M22 19A2 2 0 0 1 20 21H4A2 2 0 0 1 2 19V5A2 2 0 0 1 4 3H9L11 6H20A2 2 0 0 1 22 8Z",
  ],
  shield: [
    "M12 22C12 22 20 18 20 12V5L12 2L4 5V12C4 18 12 22 12 22Z",
  ],
  play: ["M6 4L20 12L6 20V4Z"],
  clock: [
    "M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12Z",
    "M12 6V12L16 14",
  ],
  eye: [
    "M2 12C4.5 7 8 4.5 12 4.5C16 4.5 19.5 7 22 12C19.5 17 16 19.5 12 19.5C8 19.5 4.5 17 2 12Z",
    "M15 12A3 3 0 1 1 9 12A3 3 0 1 1 15 12Z",
  ],
  code: [
    "M16 18L22 12L16 6",
    "M8 6L2 12L8 18",
  ],
  external: [
    "M18 13V19A2 2 0 0 1 16 21H5A2 2 0 0 1 3 19V8A2 2 0 0 1 5 6H11",
    "M15 3H21V9",
    "M10 14L21 3",
  ],
};

const TERMINAL_GLYPHS: Readonly<Record<IconName, string>> = {
  search: "[/]",
  x: "x",
  "chevron-right": ">",
  "chevron-down": "v",
  "arrow-left": "<-",
  "arrow-up": "^",
  "arrow-down": "v",
  database: "[db]",
  terminal: ">_",
  "file-code": "<>",
  "git-branch": "Y",
  cpu: "[#]",
  layers: "[=]",
  sparkles: "*",
  "book-open": "[B]",
  settings: "[*]",
  refresh: "@",
  check: "+",
  "alert-triangle": "!",
  copy: "[c]",
  folder: "[/]",
  shield: "[S]",
  play: "|>",
  clock: "(t)",
  eye: "(o)",
  code: "</>",
  external: "->",
};

const cachedPaths = new Map<IconName, readonly Path2D[]>();

function getCompiledPaths(name: IconName): readonly Path2D[] {
  const existing = cachedPaths.get(name);
  if (existing) return existing;
  const compiled = ICON_SVG_PATHS[name].map((segment) => new Path2D(segment));
  cachedPaths.set(name, compiled);
  return compiled;
}

function resolveToneStroke(tone: IconTone): string {
  switch (tone) {
    case "muted":
      return token("muted-foreground");
    case "primary":
      return token("primary");
    case "on-primary":
      return token("primary-foreground");
    case "ok":
      return token("status-ok");
    case "warn":
      return token("status-warn");
    case "danger":
      return token("destructive");
    case "info":
      return token("status-info");
    case "default":
    default:
      return token("foreground");
  }
}

function resolveToneTextClass(tone: IconTone): string {
  switch (tone) {
    case "muted":
      return "text-muted-foreground";
    case "primary":
      return "text-primary";
    case "on-primary":
      return "text-primary-foreground";
    case "ok":
      return "text-status-ok";
    case "warn":
      return "text-status-warn";
    case "danger":
      return "text-destructive";
    case "info":
      return "text-status-info";
    case "default":
    default:
      return "text-foreground";
  }
}

/**
 * 24x24 stroke-width-2 round-cap/join vector icon drawn natively via `Canvas`
 * and `Path2D`, tinted reactively from `theme.json` tokens with an ASCII
 * fallback when running on the TUI target.
 */
export function Icon(props: IconProps) {
  if (platform.idiom === "terminal") {
    return (
      <Text
        testID={props.testID}
        accessibilityElementsHidden
        class={`font-mono text-xs ${resolveToneTextClass(props.tone ?? "default")} ${props.class ?? ""}`}
      >
        {TERMINAL_GLYPHS[props.name]}
      </Text>
    );
  }

  return (
    <Canvas
      testID={props.testID}
      accessibilityElementsHidden
      class={`pointer-events-none shrink-0 ${props.class ?? ""}`}
      style={{
        width: props.size ?? 16,
        height: props.size ?? 16,
      }}
      draw={(cx, size) => {
        const stroke = resolveToneStroke(props.tone ?? "default");
        if (size.width <= 0 || size.height <= 0) return;
        const paths = getCompiledPaths(props.name);
        cx.save();
        cx.scale(size.width / 24, size.height / 24);
        cx.strokeStyle = stroke;
        cx.lineWidth = props.strokeWidth ?? 2;
        cx.lineCap = "round";
        cx.lineJoin = "round";
        for (const path of paths) {
          cx.stroke(path);
        }
        cx.restore();
      }}
    />
  );
}
