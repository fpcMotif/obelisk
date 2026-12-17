// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { View } from "nsh";
import { DiffView, type DiffLayout, type DiffViewClasses } from "nsh/base";

export type { DiffLayout };

export interface CodeDiffProps {
  oldValue?: string | null;
  newValue?: string | null;
  patch?: string | null;
  language?: string | null;
  layout?: DiffLayout;
  maxHeight?: number;
  softWrap?: boolean;
  contextLines?: number;
  testID?: string;
  class?: string;
}

const DIFF_LINE_HEIGHT = 20;
const MIN_DIFF_HEIGHT = 88;
const DEFAULT_MAX_DIFF_HEIGHT = 340;

const DIFF_CLASSES: DiffViewClasses = {
  gutter: "border-r border-hairline bg-surface-inset",
  lineNumber: "text-muted-foreground",
  lineNumberAdded: "text-diff-add-fg",
  lineNumberDeleted: "text-diff-del-fg",
  lineAdded: "bg-diff-add",
  lineDeleted: "bg-diff-del",
  indicatorAdded: "bg-status-ok text-diff-add-fg",
  indicatorDeleted: "bg-destructive text-diff-del-fg",
  separator: "bg-surface-inset text-xs text-muted-foreground",
  fileHeader: "border-b border-hairline bg-surface-inset text-foreground",
};

function countLines(text?: string | null): number {
  if (!text) return 0;
  let count = 1;
  for (let i = 0; i < text.length; i += 1) {
    if (text.charCodeAt(i) === 10) {
      count += 1;
    }
  }
  return count;
}

function estimateDiffHeight(
  oldValue?: string | null,
  newValue?: string | null,
  patch?: string | null,
  layout: DiffLayout = "unified",
  maxHeight: number = DEFAULT_MAX_DIFF_HEIGHT,
): number {
  const cap = Math.max(MIN_DIFF_HEIGHT, maxHeight);
  let estimatedRows = 4;
  if (patch && patch.length > 0 && !oldValue && !newValue) {
    estimatedRows = countLines(patch);
  } else {
    const oldLines = countLines(oldValue);
    const newLines = countLines(newValue);
    estimatedRows =
      layout === "split"
        ? Math.max(oldLines, newLines) + 1
        : oldLines + newLines + 1;
  }
  const rawHeight = estimatedRows * DIFF_LINE_HEIGHT + 16;
  return Math.min(cap, Math.max(MIN_DIFF_HEIGHT, rawHeight));
}

/**
 * Native virtualized code diff viewer wrapping `nsh/base` `DiffView` for
 * `Edit` (`oldValue`/`newValue`) and unified `patch` tool call evidence.
 */
export function CodeDiff(props: CodeDiffProps) {
  const height = () =>
    estimateDiffHeight(
      props.oldValue,
      props.newValue,
      props.patch,
      props.layout ?? "unified",
      props.maxHeight ?? DEFAULT_MAX_DIFF_HEIGHT,
    );

  return (
    <View
      testID={props.testID}
      style={{ height: height() }}
      class={`overflow-hidden rounded-(--radius-control) border border-hairline bg-surface-code ${
        props.class ?? ""
      }`}
    >
      <DiffView
        oldValue={props.oldValue ?? undefined}
        newValue={props.newValue ?? undefined}
        patch={
          !props.oldValue && !props.newValue
            ? (props.patch ?? undefined)
            : undefined
        }
        language={props.language ?? undefined}
        layout={props.layout ?? "unified"}
        softWrap={props.softWrap ?? false}
        contextLines={props.contextLines ?? 3}
        fontSize={12}
        lineHeight={DIFF_LINE_HEIGHT}
        indicators="bars"
        inline="word"
        classes={DIFF_CLASSES}
        class="size-full"
      />
    </View>
  );
}
