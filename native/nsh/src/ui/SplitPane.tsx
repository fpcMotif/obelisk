// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { split } from "nsh";
import {
  ResizablePanel,
  ResizablePanelGroup,
  type ResizablePanelGroupProps,
  type ResizablePanelProps,
} from "nsh/base";

export type SplitPaneProps = ResizablePanelGroupProps;
export type PaneProps = ResizablePanelProps;

/**
 * Core-driven zero-JS-per-frame resizable split layout wrapping
 * `nsh/base` `ResizablePanelGroup`.
 */
export function SplitPane(props: SplitPaneProps) {
  const [own, rest] = split(props, [
    "axis",
    "handleClass",
    "handleThumbClass",
    "handleAccessibilityLabel",
    "class",
    "children",
  ]);

  return (
    <ResizablePanelGroup
      {...rest}
      axis={own.axis ?? "horizontal"}
      handleAccessibilityLabel={own.handleAccessibilityLabel ?? "Resize panes"}
      handleClass={
        own.handleClass ??
        "bg-hairline group-hover:bg-primary/50 group-active:bg-primary transition-colors"
      }
      handleThumbClass={
        own.handleThumbClass ??
        "h-6 w-1 rounded-full bg-muted-foreground opacity-0 group-hover:opacity-60 transition"
      }
      class={`min-h-0 min-w-0 flex-1 ${own.class ?? ""}`}
    >
      {own.children}
    </ResizablePanelGroup>
  );
}

/** Individual resizable pane wrapping `nsh/base` `ResizablePanel`. */
export function Pane(props: PaneProps) {
  const [own, rest] = split(props, ["class", "children"]);

  return (
    <ResizablePanel
      {...rest}
      class={`min-h-0 min-w-0 overflow-hidden ${own.class ?? ""}`}
    >
      {own.children}
    </ResizablePanel>
  );
}
