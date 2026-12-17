// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { Text, View } from "nsh";
import { Button as BaseButton, Collapsible } from "nsh/base";
import { Icon, type IconName, type IconTone } from "./Icon";
import { DISCLOSURE_SPRING, MOTION_CLASS } from "./motion";

export type DisclosureTone = "default" | "muted" | "danger" | "info";

export interface DisclosureProps {
  open: boolean;
  onToggle: () => void;
  reveal?: boolean;
  title: string;
  subtitle?: string | null;
  monoSubtitle?: boolean;
  badge?: JSX.Element;
  trailing?: JSX.Element;
  icon?: IconName;
  tone?: DisclosureTone;
  compact?: boolean;
  testID?: string;
  class?: string;
  contentClass?: string;
  children?: JSX.Element;
}

function resolveContainerClass(tone: DisclosureTone): string {
  switch (tone) {
    case "danger":
      return "border-destructive/30 bg-destructive-tint";
    case "info":
      return "border-status-info/30 bg-status-info-tint";
    case "muted":
      return "border-hairline bg-surface-inset";
    case "default":
    default:
      return "border-border bg-card";
  }
}

function resolveTitleClass(tone: DisclosureTone): string {
  switch (tone) {
    case "danger":
      return "text-destructive";
    case "info":
      return "text-status-info";
    case "muted":
      return "text-muted-foreground";
    case "default":
    default:
      return "text-foreground";
  }
}

function resolveIconTone(tone: DisclosureTone): IconTone {
  switch (tone) {
    case "danger":
      return "danger";
    case "info":
      return "info";
    case "muted":
      return "muted";
    case "default":
    default:
      return "default";
  }
}

/**
 * Accessible expandable section wrapping `nsh/base` `Collapsible` with native
 * spring height reveal for Thinking traces, System meta, Tool calls, and build logs.
 */
export function Disclosure(props: DisclosureProps) {
  const tone = () => props.tone ?? "default";

  return (
    <Collapsible
      open={props.open}
      reveal={props.reveal ?? true}
      revealSpring={DISCLOSURE_SPRING}
      class={`overflow-hidden rounded-(--radius-control) border ${resolveContainerClass(
        tone(),
      )} ${props.class ?? ""}`}
      content={
        <View class={`border-t border-hairline px-3 py-2.5 ${props.contentClass ?? ""}`}>
          {props.children}
        </View>
      }
    >
      <BaseButton
        testID={props.testID}
        expanded={props.open}
        accessibilityState={{ expanded: props.open }}
        accessibilityLabel={
          props.subtitle ? `${props.title}: ${props.subtitle}` : props.title
        }
        onPress={props.onToggle}
        class={`flex-row items-center justify-between gap-2 transition-colors ${
          MOTION_CLASS.instant
        } hover:bg-accent/50 focus-visible:border-ring ${
          props.compact ? "px-2.5 py-1.5" : "px-3 py-2"
        }`}
      >
        <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
          <Icon
            name={props.open ? "chevron-down" : "chevron-right"}
            size={13}
            tone={resolveIconTone(tone())}
          />
          <If when={props.icon}>
            {(iconName) => (
              <Icon name={iconName()} size={13} tone={resolveIconTone(tone())} />
            )}
          </If>
          <Text class={`shrink-0 text-xs font-medium ${resolveTitleClass(tone())}`}>
            {props.title}
          </Text>
          <If when={props.subtitle}>
            <Text
              class={`min-w-0 flex-1 line-clamp-1 text-xs text-muted-foreground ${
                props.monoSubtitle ? "font-mono" : ""
              }`}
            >
              {props.subtitle}
            </Text>
          </If>
        </View>
        <View class="shrink-0 flex-row items-center gap-1.5">
          {props.badge}
          {props.trailing}
        </View>
      </BaseButton>
    </Collapsible>
  );
}
