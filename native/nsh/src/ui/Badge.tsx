// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { Text, View } from "nsh";
import { Icon, type IconName, type IconTone } from "./Icon";

export type BadgeVariant =
  | "neutral"
  | "primary"
  | "ok"
  | "warn"
  | "danger"
  | "info"
  | "outline";

export type BadgeSize = "xs" | "sm";

export interface BadgeProps {
  variant?: BadgeVariant;
  size?: BadgeSize;
  label?: string | number | null;
  icon?: IconName;
  mono?: boolean;
  testID?: string;
  class?: string;
  children?: JSX.Element;
}

function variantContainerClass(variant: BadgeVariant): string {
  switch (variant) {
    case "primary":
      return "border-transparent bg-primary-tint";
    case "ok":
      return "border-transparent bg-status-ok-tint";
    case "warn":
      return "border-transparent bg-status-warn-tint";
    case "danger":
      return "border-transparent bg-destructive-tint";
    case "info":
      return "border-transparent bg-status-info-tint";
    case "outline":
      return "border-border bg-transparent";
    case "neutral":
    default:
      return "border-transparent bg-secondary";
  }
}

function variantTextClass(variant: BadgeVariant): string {
  switch (variant) {
    case "primary":
      return "text-primary";
    case "ok":
      return "text-status-ok";
    case "warn":
      return "text-status-warn";
    case "danger":
      return "text-destructive";
    case "info":
      return "text-status-info";
    case "outline":
      return "text-muted-foreground";
    case "neutral":
    default:
      return "text-secondary-foreground";
  }
}

function variantIconTone(variant: BadgeVariant): IconTone {
  switch (variant) {
    case "primary":
      return "primary";
    case "ok":
      return "ok";
    case "warn":
      return "warn";
    case "danger":
      return "danger";
    case "info":
      return "info";
    case "outline":
    case "neutral":
    default:
      return "muted";
  }
}

/** Compact concentric-radius status and provenance badge using semantic theme tokens. */
export function Badge(props: BadgeProps) {
  const variant = () => props.variant ?? "neutral";
  const sizeClass = () =>
    (props.size ?? "xs") === "sm" ? "h-6 px-2 gap-1.5" : "h-5 px-1.5 gap-1";

  return (
    <View
      testID={props.testID}
      class={`shrink-0 flex-row items-center rounded-(--radius-badge) border ${sizeClass()} ${variantContainerClass(
        variant(),
      )} ${props.class ?? ""}`}
    >
      <If when={props.icon}>
        {(iconName) => (
          <Icon name={iconName()} size={11} tone={variantIconTone(variant())} />
        )}
      </If>
      <If when={props.label !== undefined && props.label !== null}>
        <Text
          class={`line-clamp-1 text-[11px] font-medium ${
            props.mono ? "font-mono" : ""
          } ${variantTextClass(variant())}`}
        >
          {String(props.label)}
        </Text>
      </If>
      {props.children}
    </View>
  );
}
