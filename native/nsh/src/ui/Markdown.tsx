// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import {
  TextView,
  type TextViewClasses,
  type TextViewCodeAction,
  type TextViewProps,
} from "nsh/base";

export interface MarkdownProps {
  markdown: string;
  compact?: boolean;
  selectable?: boolean;
  links?: "report" | "open";
  onLinkPress?: TextViewProps["onLinkPress"];
  testID?: string;
  class?: string;
}

const CODE_BLOCK_ACTIONS: TextViewCodeAction[] = [
  { id: "copy", label: "Copy code" },
];

const REGULAR_CLASSES: TextViewClasses = {
  root: "text-sm leading-relaxed text-foreground",
  paragraph: "text-sm leading-relaxed text-foreground",
  heading: "font-semibold text-foreground",
  heading1: "text-base font-semibold text-foreground",
  heading2: "text-sm font-semibold text-foreground",
  heading3: "text-xs font-semibold text-foreground",
  blockquote: "border-l-2 border-border pl-3 text-muted-foreground",
  codeBlock: "rounded-(--radius-control) border border-hairline bg-surface-code",
  codeBlockCode: "font-mono text-xs text-foreground",
  code: "rounded-(--radius-badge) bg-surface-code px-1 py-0.5 font-mono text-xs text-foreground",
  link: "text-primary underline",
  tableGrid: "border-hairline",
  tableHead: "bg-surface-inset",
  tableCell: "border-hairline px-2.5 py-1.5 text-xs text-foreground",
  tableHeaderCell: "font-semibold text-foreground",
  rule: "border-hairline",
  listMarker: "text-muted-foreground",
};

const COMPACT_CLASSES: TextViewClasses = {
  ...REGULAR_CLASSES,
  root: "text-xs leading-relaxed text-foreground",
  paragraph: "text-xs leading-relaxed text-foreground",
  heading1: "text-sm font-semibold text-foreground",
  heading2: "text-xs font-semibold text-foreground",
  heading3: "text-xs font-semibold text-foreground",
};

/**
 * Native CommonMark/GFM markdown surface wrapping `nsh/base` `TextView`
 * with theme-token typography, code block copy actions, and safe link reporting.
 */
export function Markdown(props: MarkdownProps) {
  return (
    <TextView
      testID={props.testID}
      markdown={props.markdown}
      selectable={props.selectable ?? true}
      links={props.links ?? "report"}
      onLinkPress={props.onLinkPress}
      codeBlockActions={CODE_BLOCK_ACTIONS}
      classes={props.compact ? COMPACT_CLASSES : REGULAR_CLASSES}
      class={props.class}
    />
  );
}
