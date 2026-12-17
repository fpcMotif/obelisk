// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { Text, View } from "nsh";
import { Select as BaseSelect, type SelectItem } from "nsh/base";
import { Icon, type IconName } from "./Icon";
import { MOTION_CLASS, POPUP_MOTION } from "./motion";

export type { SelectItem };

export interface SelectProps {
  items: SelectItem[];
  value: string | null;
  onChange: (value: string) => void;
  placeholder?: string;
  accessibilityLabel: string;
  testID?: string;
  searchable?: boolean;
  searchPlaceholder?: string;
  disabled?: boolean;
  leadingIcon?: IconName;
  size?: "sm" | "md";
  class?: string;
}

/** Accessible dropdown/sheet select wrapping `nsh/base` `Select` with theme-token styling. */
export function Select(props: SelectProps) {
  const selectedTitle = () => {
    const current = props.value;
    if (current === null || current === undefined) return null;
    const matched = props.items.find((item) => item.value === current);
    return matched ? matched.title : null;
  };

  const heightClass = () => ((props.size ?? "sm") === "md" ? "h-8" : "h-7");

  return (
    <BaseSelect
      testID={props.testID}
      accessibilityLabel={props.accessibilityLabel}
      items={props.items}
      value={props.value}
      placeholder={props.placeholder ?? "Select…"}
      searchable={props.searchable}
      searchPlaceholder={props.searchPlaceholder ?? "Filter options…"}
      searchAccessibilityLabel={`Filter ${props.accessibilityLabel}`}
      disabled={props.disabled}
      offset={4}
      class={props.class}
      popupClass={`min-w-44 max-h-72 rounded-(--radius) border border-border bg-popover p-1 shadow-md transition-all ${MOTION_CLASS.fast}`}
      popupStartingClass={POPUP_MOTION.startingClass}
      popupEndingClass={POPUP_MOTION.endingClass}
      listClass="gap-0.5"
      searchClass="mb-1 h-7 rounded-(--radius-control) border border-input bg-card px-2 text-xs text-foreground placeholder:text-muted-foreground"
      itemClass="flex-row items-center rounded-(--radius-control) px-2.5 py-1.5 text-xs text-popover-foreground focus:bg-accent selected:bg-primary-tint selected:font-medium selected:text-primary disabled:opacity-45"
      groupClass="px-2.5 pt-2 pb-1 text-[10px] font-semibold uppercase tracking-wider text-muted-foreground"
      empty={
        <View class="px-3 py-3 items-center">
          <Text class="text-xs text-muted-foreground">No matching options</Text>
        </View>
      }
      onChange={({ value }) => {
        if (value !== null) {
          props.onChange(value);
        }
      }}
      trigger={
        <View
          class={`flex-row items-center justify-between gap-1.5 rounded-(--radius-control) border border-input bg-card px-2.5 transition-colors ${
            MOTION_CLASS.instant
          } hover:bg-accent/60 focus-visible:border-ring disabled:opacity-45 ${heightClass()}`}
        >
          <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
            <If when={props.leadingIcon}>
              {(iconName) => <Icon name={iconName()} size={13} tone="muted" />}
            </If>
            <Text
              class={`min-w-0 flex-1 line-clamp-1 text-xs ${
                selectedTitle() ? "font-medium text-foreground" : "text-muted-foreground"
              }`}
            >
              {selectedTitle() ?? props.placeholder ?? "Select…"}
            </Text>
          </View>
          <Icon name="chevron-down" size={12} tone="muted" />
        </View>
      }
    />
  );
}
