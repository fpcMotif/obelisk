// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { JSX } from "nsh";
import { split, Text } from "nsh";
import { Button as BaseButton, type ButtonProps as BaseButtonProps } from "nsh/base";
import { Icon, type IconName, type IconTone } from "./Icon";
import { MOTION_CLASS, PRESS_SCALE } from "./motion";

export type ButtonVariant = "primary" | "secondary" | "outline" | "ghost" | "danger";
export type ButtonSize = "sm" | "md";

export interface ButtonProps extends BaseButtonProps {
  variant?: ButtonVariant;
  size?: ButtonSize;
  icon?: IconName;
  trailingIcon?: IconName;
  iconTone?: IconTone;
  label?: string;
}

export interface IconButtonProps extends Omit<BaseButtonProps, "accessibilityLabel"> {
  icon: IconName;
  accessibilityLabel: string;
  variant?: ButtonVariant;
  size?: ButtonSize;
  iconTone?: IconTone;
}

function resolveButtonSurface(variant: ButtonVariant, selected: boolean): string {
  if (selected && variant !== "primary" && variant !== "danger") {
    return "border-primary/40 bg-primary-tint hover:bg-primary-tint";
  }
  switch (variant) {
    case "primary":
      return "border-primary bg-primary hover:opacity-90";
    case "outline":
      return "border-input bg-card hover:bg-accent/60";
    case "ghost":
      return "border-transparent bg-transparent hover:bg-accent/70";
    case "danger":
      return "border-destructive/30 bg-destructive-tint hover:opacity-90";
    case "secondary":
    default:
      return "border-hairline bg-secondary hover:bg-accent";
  }
}

function resolveButtonTextClass(variant: ButtonVariant, selected: boolean): string {
  if (selected && variant !== "primary" && variant !== "danger") {
    return "text-primary";
  }
  switch (variant) {
    case "primary":
      return "text-primary-foreground";
    case "danger":
      return "text-destructive";
    case "ghost":
      return "text-foreground";
    case "outline":
      return "text-foreground";
    case "secondary":
    default:
      return "text-secondary-foreground";
  }
}

function resolveButtonIconTone(
  variant: ButtonVariant,
  selected: boolean,
  explicitTone?: IconTone,
): IconTone {
  if (explicitTone) return explicitTone;
  if (selected && variant !== "primary" && variant !== "danger") {
    return "primary";
  }
  switch (variant) {
    case "primary":
      return "on-primary";
    case "danger":
      return "danger";
    case "ghost":
      return "muted";
    case "outline":
    case "secondary":
    default:
      return "default";
  }
}

/** Accessible button control wrapping `nsh/base` `Button` with semantic theme variants. */
export function Button(props: ButtonProps) {
  const [own, rest] = split(props, [
    "variant",
    "size",
    "icon",
    "trailingIcon",
    "iconTone",
    "label",
    "selected",
    "class",
    "children",
  ]);

  const variant = () => own.variant ?? "secondary";
  const selected = () => Boolean(own.selected);
  const sizeClass = () =>
    (own.size ?? "sm") === "md" ? "h-8 px-3 gap-1.5" : "h-7 px-2.5 gap-1.5";
  const iconSize = () => ((own.size ?? "sm") === "md" ? 15 : 13);

  return (
    <BaseButton
      {...rest}
      selected={own.selected}
      class={`shrink-0 flex-row items-center justify-center rounded-(--radius-control) border transition-all ${
        MOTION_CLASS.instant
      } ${PRESS_SCALE.button} focus-visible:border-ring disabled:opacity-45 ${sizeClass()} ${resolveButtonSurface(
        variant(),
        selected(),
      )} ${own.class ?? ""}`}
    >
      <If when={own.icon}>
        {(iconName) => (
          <Icon
            name={iconName()}
            size={iconSize()}
            tone={resolveButtonIconTone(variant(), selected(), own.iconTone)}
          />
        )}
      </If>
      <If when={own.label}>
        <Text
          class={`line-clamp-1 text-xs font-medium ${resolveButtonTextClass(
            variant(),
            selected(),
          )}`}
        >
          {own.label}
        </Text>
      </If>
      {own.children}
      <If when={own.trailingIcon}>
        {(iconName) => (
          <Icon
            name={iconName()}
            size={iconSize()}
            tone={resolveButtonIconTone(variant(), selected(), own.iconTone)}
          />
        )}
      </If>
    </BaseButton>
  );
}

/** Compact square icon button wrapping `nsh/base` `Button` with required `accessibilityLabel`. */
export function IconButton(props: IconButtonProps): JSX.Element {
  const [own, rest] = split(props, [
    "icon",
    "accessibilityLabel",
    "variant",
    "size",
    "iconTone",
    "selected",
    "hitSlop",
    "class",
    "children",
  ]);

  const variant = () => own.variant ?? "ghost";
  const selected = () => Boolean(own.selected);
  const sizeClass = () => ((own.size ?? "sm") === "md" ? "size-8" : "size-7");
  const iconSize = () => ((own.size ?? "sm") === "md" ? 16 : 14);

  return (
    <BaseButton
      {...rest}
      selected={own.selected}
      accessibilityLabel={own.accessibilityLabel}
      hitSlop={own.hitSlop ?? 4}
      class={`shrink-0 items-center justify-center rounded-(--radius-control) border transition-all ${
        MOTION_CLASS.instant
      } ${PRESS_SCALE.iconButton} focus-visible:border-ring disabled:opacity-45 ${sizeClass()} ${resolveButtonSurface(
        variant(),
        selected(),
      )} ${own.class ?? ""}`}
    >
      <Icon
        name={own.icon}
        size={iconSize()}
        tone={resolveButtonIconTone(variant(), selected(), own.iconTone)}
      />
      {own.children}
    </BaseButton>
  );
}
