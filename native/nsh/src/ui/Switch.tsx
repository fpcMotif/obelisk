// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { Text, View } from "nsh";
import { Switch as BaseSwitch } from "nsh/base";

export interface SwitchProps {
  checked: boolean;
  onChange: (checked: boolean) => void;
  label?: string;
  description?: string;
  accessibilityLabel?: string;
  accessibilityHint?: string;
  disabled?: boolean;
  testID?: string;
  class?: string;
}

/** Immediate boolean toggle wrapping `nsh/base` `Switch` with semantic track and thumb tokens. */
export function Switch(props: SwitchProps) {
  return (
    <BaseSwitch
      testID={props.testID}
      checked={props.checked}
      disabled={props.disabled}
      accessibilityLabel={props.accessibilityLabel ?? props.label}
      accessibilityHint={props.accessibilityHint ?? props.description}
      hitSlop={6}
      trackClass="w-9 h-5 shrink-0 rounded-full bg-input p-0.5 transition-colors duration-150 checked:bg-primary focus-visible:border focus-visible:border-ring disabled:opacity-45 motion-reduce:transition-none"
      thumbClass="size-4 rounded-full bg-card shadow-xs transition-transform duration-150 checked:translate-x-4 motion-reduce:transition-none"
      onChange={({ checked }) => props.onChange(checked)}
      class={`flex-row items-center gap-2.5 ${props.class ?? ""}`}
    >
      <If when={props.label || props.description}>
        <View class="min-w-0 flex-1 gap-0.5">
          <If when={props.label}>
            <Text class="text-xs font-medium text-foreground">{props.label}</Text>
          </If>
          <If when={props.description}>
            <Text class="text-[11px] text-muted-foreground">{props.description}</Text>
          </If>
        </View>
      </If>
    </BaseSwitch>
  );
}
