// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { Text, View } from "nsh";
import { Tab, Tabs } from "nsh/base";
import { Icon, type IconName } from "./Icon";
import { MOTION_CLASS } from "./motion";

export type TabsVariant = "segmented" | "underline";
export type TabsSize = "sm" | "md";

export interface TabsBarProps {
  accessibilityLabel?: string;
  variant?: TabsVariant;
  size?: TabsSize;
  testID?: string;
  class?: string;
  children?: JSX.Element;
}

export interface TabButtonProps {
  selected: boolean;
  onPress: () => void;
  label: string;
  icon?: IconName;
  count?: number | string | null;
  badge?: JSX.Element;
  disabled?: boolean;
  accessibilityLabel?: string;
  testID?: string;
  size?: TabsSize;
  class?: string;
  children?: JSX.Element;
}

/**
 * Horizontal tab list wrapping `nsh/base` `Tabs` with a native spring-driven
 * pill (`segmented`) or underline (`underline`) active indicator.
 */
export function TabsBar(props: TabsBarProps) {
  const isUnderline = () => (props.variant ?? "segmented") === "underline";

  return (
    <Tabs
      testID={props.testID}
      orientation="horizontal"
      accessibilityLabel={props.accessibilityLabel ?? "Sections"}
      indicatorClass={
        isUnderline()
          ? "bottom-0 h-0.5 bg-primary"
          : "inset-y-1 rounded-(--radius-control) bg-surface-raised shadow-xs"
      }
      class={
        isUnderline()
          ? `flex-row items-center gap-1 border-b border-hairline px-1 ${props.class ?? ""}`
          : `flex-row items-center gap-0.5 rounded-(--radius) border border-hairline bg-surface-inset p-1 ${
              props.class ?? ""
            }`
      }
    >
      {props.children}
    </Tabs>
  );
}

/** Individual tab item wrapping `nsh/base` `Tab` with optional icon and live count pill. */
export function TabButton(props: TabButtonProps) {
  const heightClass = () => ((props.size ?? "sm") === "md" ? "h-7 px-3" : "h-6 px-2.5");

  return (
    <Tab
      testID={props.testID}
      selected={props.selected}
      disabled={props.disabled}
      accessibilityLabel={props.accessibilityLabel}
      hitSlop={3}
      onPress={props.onPress}
      class={`group flex-row items-center justify-center gap-1.5 rounded-(--radius-control) transition-colors ${
        MOTION_CLASS.instant
      } hover:bg-accent/50 focus-visible:border focus-visible:border-ring disabled:opacity-45 ${heightClass()} ${
        props.class ?? ""
      }`}
    >
      <If when={props.icon}>
        {(iconName) => (
          <Icon
            name={iconName()}
            size={13}
            tone={props.selected ? "primary" : "muted"}
          />
        )}
      </If>
      <Text
        class={`text-xs font-medium ${
          props.selected ? "text-foreground" : "text-muted-foreground"
        }`}
      >
        {props.label}
      </Text>
      <If when={props.count !== undefined && props.count !== null}>
        <View
          class={`h-4 min-w-4 items-center justify-center rounded-(--radius-badge) px-1 ${
            props.selected ? "bg-primary-tint" : "bg-secondary"
          }`}
        >
          <Text
            class={`font-mono text-[10px] font-medium ${
              props.selected ? "text-primary" : "text-muted-foreground"
            }`}
          >
            {String(props.count)}
          </Text>
        </View>
      </If>
      {props.badge}
      {props.children}
    </Tab>
  );
}

export { TabButton as TabItem };
