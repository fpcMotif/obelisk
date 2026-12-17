// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { platform, Text, View } from "nsh";
import { TitleBar } from "nsh/base";
import { isAvailable as isDesktopWindowAvailable } from "nsh/desktop";
import { Icon, type IconName } from "./Icon";

export interface WindowChromeProps {
  title?: string;
  subtitle?: string;
  icon?: IconName;
  leading?: JSX.Element;
  center?: JSX.Element;
  trailing?: JSX.Element;
  testID?: string;
  class?: string;
  children?: JSX.Element;
}

/**
 * Top desktop window header wrapping `nsh/base` `TitleBar` when desktop window
 * APIs are active (automatically clearing macOS traffic lights and GTK window
 * buttons), with a plain `View` fallback on TUI and non-desktop targets.
 */
export function WindowChrome(props: WindowChromeProps) {
  const barClass = () =>
    `min-h-10 shrink-0 flex-row items-center justify-between gap-3 border-b border-hairline bg-sidebar px-3 ${
      props.class ?? ""
    }`;

  const renderInner = () => (
    <>
      <View class="shrink-0 flex-row items-center gap-2">
        {props.leading}
        <If when={props.title}>
          <View class="flex-row items-center gap-1.5">
            <Icon name={props.icon ?? "layers"} size={15} tone="primary" />
            <Text class="text-xs font-semibold tracking-tight text-sidebar-foreground">
              {props.title}
            </Text>
          </View>
        </If>
        <If when={props.subtitle}>
          <Text class="text-[11px] text-muted-foreground">{props.subtitle}</Text>
        </If>
      </View>
      <View class="flex-1 flex-row items-center justify-center gap-2">
        {props.center}
        {props.children}
      </View>
      <View class="shrink-0 flex-row items-center justify-end gap-2">
        {props.trailing}
      </View>
    </>
  );

  if (isDesktopWindowAvailable && platform.idiom !== "terminal") {
    return (
      <TitleBar testID={props.testID} class={barClass()}>
        {renderInner()}
      </TitleBar>
    );
  }

  return (
    <View testID={props.testID} class={barClass()}>
      {renderInner()}
    </View>
  );
}
