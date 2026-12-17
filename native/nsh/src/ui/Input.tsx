// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { InputRef, ViewRef } from "nsh";
import { signal, Text, View } from "nsh";
import { Input, type InputProps } from "nsh/base";
import { IconButton } from "./Button";
import { Icon } from "./Icon";
import { MOTION_CLASS } from "./motion";

export interface SearchFieldProps {
  value: string;
  onChange: (value: string) => void;
  onSubmit?: () => void;
  placeholder?: string;
  accessibilityLabel: string;
  testID?: string;
  clearTestID?: string;
  size?: "sm" | "md";
  disabled?: boolean;
  inputRef?: (ref: InputRef) => void;
  class?: string;
}

/** Search input with leading vector search icon and instant clear button. */
export function SearchField(props: SearchFieldProps) {
  let localRef: InputRef | undefined;

  const attachRef = (node: InputRef) => {
    localRef = node;
    props.inputRef?.(node);
  };

  const heightClass = () => ((props.size ?? "sm") === "md" ? "h-8" : "h-7");

  return (
    <View
      class={`flex-row items-center gap-1.5 rounded-(--radius-control) border border-input bg-card px-2.5 transition-colors ${
        MOTION_CLASS.instant
      } focus-within:border-ring ${heightClass()} ${
        props.disabled ? "opacity-45" : ""
      } ${props.class ?? ""}`}
    >
      <Icon name="search" size={13} tone="muted" />
      <Input
        ref={attachRef}
        testID={props.testID}
        accessibilityLabel={props.accessibilityLabel}
        placeholder={props.placeholder}
        value={props.value}
        disabled={props.disabled}
        autoCapitalize="none"
        autoCorrect={false}
        returnKeyType="search"
        submitBehavior="submit"
        onChange={({ value }) => props.onChange(value)}
        onSubmit={() => props.onSubmit?.()}
        class="min-w-0 flex-1 bg-transparent py-1 text-xs text-foreground placeholder:text-muted-foreground"
      />
      <If when={props.value.length > 0 && !props.disabled}>
        <IconButton
          icon="x"
          size="sm"
          variant="ghost"
          class="size-5"
          testID={props.clearTestID ?? (props.testID ? `${props.testID}-clear` : undefined)}
          accessibilityLabel={`Clear ${props.accessibilityLabel}`}
          onPress={() => {
            props.onChange("");
            localRef?.focus();
          }}
        />
      </If>
    </View>
  );
}

export interface FieldProps {
  label: string;
  value: string;
  onChange: (value: string) => void;
  placeholder?: string;
  error?: string | null;
  help?: string;
  multiline?: boolean;
  masked?: boolean;
  readonly?: boolean;
  disabled?: boolean;
  keyboardType?: InputProps["keyboardType"];
  returnKeyType?: InputProps["returnKeyType"];
  onSubmit?: () => void;
  inputRef?: (ref: InputRef) => void;
  testID?: string;
  class?: string;
}

/** Accessible labelled form field with validation error and helper description support. */
export function Field(props: FieldProps) {
  const descriptionRef = signal<ViewRef>();
  const message = () => props.error ?? props.help;

  return (
    <View class={`gap-1.5 ${props.class ?? ""}`}>
      <Text class="text-xs font-medium text-foreground">{props.label}</Text>
      <Input
        ref={props.inputRef}
        testID={props.testID}
        value={props.value}
        placeholder={props.placeholder}
        onChange={({ value }) => props.onChange(value)}
        onSubmit={() => props.onSubmit?.()}
        accessibilityLabel={props.label}
        accessibilityState={{ invalid: Boolean(props.error) }}
        accessibilityDescribedBy={message() ? (descriptionRef() ?? null) : null}
        multiline={props.multiline}
        masked={props.masked}
        readonly={props.readonly}
        disabled={props.disabled}
        keyboardType={props.keyboardType}
        returnKeyType={props.returnKeyType}
        class={`rounded-(--radius-control) border bg-card px-2.5 py-1.5 text-xs text-foreground placeholder:text-muted-foreground transition-colors ${
          MOTION_CLASS.instant
        } ${props.multiline ? "min-h-20" : "h-8"} ${
          props.error ? "border-destructive" : "border-input focus-visible:border-ring"
        } disabled:opacity-45`}
      />
      <If when={message()}>
        <Text
          ref={descriptionRef}
          class={`text-[11px] ${props.error ? "text-destructive" : "text-muted-foreground"}`}
        >
          {message()}
        </Text>
      </If>
    </View>
  );
}
