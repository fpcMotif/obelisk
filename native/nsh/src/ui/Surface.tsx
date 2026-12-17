// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { cleanup, Clipboard, signal, Text, View } from "nsh";
import { Button } from "./Button";
import { Icon, type IconName } from "./Icon";

export type SurfaceTone = "card" | "inset" | "raised" | "code" | "sidebar";

export interface SurfaceProps {
  tone?: SurfaceTone;
  bordered?: boolean;
  padded?: boolean;
  testID?: string;
  class?: string;
  children?: JSX.Element;
}

function resolveSurfaceClass(tone: SurfaceTone): string {
  switch (tone) {
    case "inset":
      return "bg-surface-inset";
    case "raised":
      return "bg-surface-raised";
    case "code":
      return "bg-surface-code";
    case "sidebar":
      return "bg-sidebar";
    case "card":
    default:
      return "bg-card";
  }
}

/** Semantic structural container backed strictly by `theme.json` surface tokens. */
export function Surface(props: SurfaceProps) {
  return (
    <View
      testID={props.testID}
      class={`rounded-(--radius) ${
        (props.bordered ?? true) ? "border border-hairline" : ""
      } ${resolveSurfaceClass(props.tone ?? "card")} ${
        (props.padded ?? true) ? "p-3" : ""
      } ${props.class ?? ""}`}
    >
      {props.children}
    </View>
  );
}

export interface CardProps {
  title?: string;
  description?: string;
  icon?: IconName;
  badge?: JSX.Element;
  actions?: JSX.Element;
  padded?: boolean;
  testID?: string;
  class?: string;
  bodyClass?: string;
  children?: JSX.Element;
}

/** Concentric outer card surface (`radius-card`) with optional structured header. */
export function Card(props: CardProps) {
  return (
    <View
      testID={props.testID}
      class={`overflow-hidden rounded-(--radius-card) border border-border bg-card ${
        props.class ?? ""
      }`}
    >
      <If when={props.title || props.description || props.icon}>
        <View class="flex-row items-start justify-between gap-3 border-b border-hairline px-4 py-3">
          <View class="min-w-0 flex-1 gap-1">
            <View class="flex-row items-center gap-2">
              <If when={props.icon}>
                {(iconName) => <Icon name={iconName()} size={15} tone="primary" />}
              </If>
              <If when={props.title}>
                <Text role="header" class="text-sm font-semibold text-card-foreground">
                  {props.title}
                </Text>
              </If>
              {props.badge}
            </View>
            <If when={props.description}>
              <Text class="text-xs leading-relaxed text-muted-foreground">
                {props.description}
              </Text>
            </If>
          </View>
          <View class="shrink-0 flex-row items-center gap-2">{props.actions}</View>
        </View>
      </If>
      <View class={`gap-3 ${(props.padded ?? true) ? "p-4" : ""} ${props.bodyClass ?? ""}`}>
        {props.children}
      </View>
    </View>
  );
}

export interface SectionHeaderProps {
  title: string;
  subtitle?: string;
  icon?: IconName;
  badge?: JSX.Element;
  actions?: JSX.Element;
  testID?: string;
  class?: string;
}

/** Dense pane or group header row with aligned title, optional badge, and trailing actions. */
export function SectionHeader(props: SectionHeaderProps) {
  return (
    <View
      testID={props.testID}
      class={`flex-row items-center justify-between gap-2 ${props.class ?? ""}`}
    >
      <View class="min-w-0 flex-1 gap-0.5">
        <View class="flex-row items-center gap-1.5">
          <If when={props.icon}>
            {(iconName) => <Icon name={iconName()} size={14} tone="muted" />}
          </If>
          <Text role="header" class="line-clamp-1 text-xs font-semibold text-foreground">
            {props.title}
          </Text>
          {props.badge}
        </View>
        <If when={props.subtitle}>
          <Text class="line-clamp-1 text-[11px] text-muted-foreground">
            {props.subtitle}
          </Text>
        </If>
      </View>
      <View class="shrink-0 flex-row items-center gap-1.5">{props.actions}</View>
    </View>
  );
}

export interface SeparatorProps {
  orientation?: "horizontal" | "vertical";
  subtle?: boolean;
  class?: string;
}

/** 1pt structural rule (`hairline` by default, `border` when strong). */
export function Separator(props: SeparatorProps) {
  const isVertical = () => (props.orientation ?? "horizontal") === "vertical";
  const colorClass = () => ((props.subtle ?? true) ? "bg-hairline" : "bg-border");

  return (
    <View
      accessibilityElementsHidden
      class={`shrink-0 ${isVertical() ? "h-full w-px" : "h-px w-full"} ${colorClass()} ${
        props.class ?? ""
      }`}
    />
  );
}

export interface EmptyStateProps {
  icon?: IconName;
  title: string;
  description?: string;
  action?: JSX.Element;
  actionLabel?: string;
  actionTestID?: string;
  onAction?: () => void;
  compact?: boolean;
  testID?: string;
  class?: string;
}

/** Centered empty/zero-results notice with optional primary remediation action. */
export function EmptyState(props: EmptyStateProps) {
  return (
    <View
      testID={props.testID}
      class={`items-center justify-center gap-2.5 text-center ${
        props.compact ? "px-4 py-6" : "flex-1 px-6 py-10"
      } ${props.class ?? ""}`}
    >
      <If when={props.icon}>
        {(iconName) => (
          <View class="size-9 items-center justify-center rounded-(--radius) border border-hairline bg-surface-inset">
            <Icon name={iconName()} size={18} tone="muted" />
          </View>
        )}
      </If>
      <View class="max-w-sm items-center gap-1">
        <Text class="text-center text-sm font-semibold text-foreground">{props.title}</Text>
        <If when={props.description}>
          <Text class="text-center text-xs leading-relaxed text-muted-foreground">
            {props.description}
          </Text>
        </If>
      </View>
      {props.action ??
        (props.actionLabel && props.onAction ? (
          <Button
            variant="secondary"
            size="sm"
            label={props.actionLabel}
            testID={props.actionTestID}
            onPress={props.onAction}
          />
        ) : null)}
    </View>
  );
}

export interface KeyValueRowProps {
  label: string;
  value?: string | number | null;
  mono?: boolean;
  selectable?: boolean;
  copyText?: string | null;
  copyTestID?: string;
  valueTestID?: string;
  trailing?: JSX.Element;
  testID?: string;
  class?: string;
  children?: JSX.Element;
}

/** Aligned provenance / diagnostic metadata row with optional one-click clipboard copy. */
export function KeyValueRow(props: KeyValueRowProps) {
  const copied = signal(false);
  let copyTimer: number | undefined;
  cleanup(() => clearTimeout(copyTimer));

  const handleCopy = () => {
    const text = props.copyText;
    if (!text) return;
    void Clipboard.writeText(text).then(() => {
      copied.set(true);
      clearTimeout(copyTimer);
      copyTimer = setTimeout(() => {
        copied.set(false);
      }, 1500);
    });
  };

  return (
    <View
      testID={props.testID}
      class={`flex-row items-start justify-between gap-3 py-1.5 ${props.class ?? ""}`}
    >
      <Text class="w-36 shrink-0 text-xs font-medium text-muted-foreground">
        {props.label}
      </Text>
      <View
        selectable={props.selectable ?? true}
        class="min-w-0 flex-1 flex-row items-center justify-end gap-2"
      >
        <If when={props.value !== undefined && props.value !== null}>
          <Text
            testID={props.valueTestID}
            class={`min-w-0 flex-1 text-right text-xs text-foreground ${
              props.mono ? "font-mono" : ""
            }`}
          >
            {String(props.value)}
          </Text>
        </If>
        {props.children}
        <If when={props.copyText}>
          <Button
            variant="ghost"
            size="sm"
            class="h-6 px-2"
            icon={copied() ? "check" : "copy"}
            iconTone={copied() ? "ok" : "muted"}
            label={copied() ? "Copied" : "Copy"}
            testID={props.copyTestID}
            accessibilityLabel={`Copy ${props.label}`}
            onPress={handleCopy}
          />
        </If>
        {props.trailing}
      </View>
    </View>
  );
}
