// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import * as Component from "effect/ui/Component"
import * as View from "effect/ui/View"

/**
 * Platform-free native UI element vocabulary (`Host: never`).
 *
 * All components in `src/app/` construct views exclusively through this
 * `View.Vocabulary<PortableElements>` and talk to the outside world only via
 * Effect services and `Renderer.Host<Node>`.
 *
 * The prop and style types mirror native desktop/mobile control semantics so
 * the exact same component tree mounts unchanged onto:
 * - `effect-swiftui` (`makeHost(bridge)` on macOS 15+),
 * - `effect/ui/testing` (`TestHost`, `Play`, `Scene`, `Story` in `bun test`),
 * - future NativeScript or NSH `Renderer.Host<Node>` implementations.
 */

export type PortableColor =
  | "primary"
  | "secondary"
  | "accent"
  | { readonly light: `#${string}`; readonly dark: `#${string}` }

export type PortableTextStyle =
  | "largeTitle"
  | "title"
  | "title2"
  | "title3"
  | "headline"
  | "subheadline"
  | "body"
  | "callout"
  | "footnote"
  | "caption"
  | "caption2"

export type PortableAlignment =
  | "topLeading"
  | "top"
  | "topTrailing"
  | "leading"
  | "center"
  | "trailing"
  | "bottomLeading"
  | "bottom"
  | "bottomTrailing"

export type PortablePadding =
  | number
  | {
      readonly top?: number
      readonly leading?: number
      readonly bottom?: number
      readonly trailing?: number
    }

export interface PortableBorder {
  readonly color: PortableColor
  readonly width: number
}

export interface BaseBoxStyle {
  readonly width?: number
  readonly height?: number
  readonly minWidth?: number
  readonly idealWidth?: number
  readonly maxWidth?: number | "fill"
  readonly minHeight?: number
  readonly idealHeight?: number
  readonly maxHeight?: number | "fill"
  readonly frameAlignment?: PortableAlignment
  readonly fixedSize?: boolean | { readonly horizontal: boolean; readonly vertical: boolean }
  readonly layoutPriority?: number
  readonly zIndex?: number
  readonly padding?: PortablePadding
  readonly fill?: PortableColor
  readonly cornerRadius?: number
  readonly border?: PortableBorder
  readonly opacity?: number
}

export interface StackStyle extends BaseBoxStyle {
  readonly spacing?: number
  readonly alignment?: "leading" | "center" | "trailing"
}

export interface RowStyle extends BaseBoxStyle {
  readonly spacing?: number
  readonly alignment?: "top" | "center" | "bottom"
}

export interface ZStackStyle extends BaseBoxStyle {
  readonly alignment?: PortableAlignment
}

export interface TextElementStyle extends BaseBoxStyle {
  readonly foreground?: PortableColor
  readonly textStyle?: PortableTextStyle
}

export interface TintableStyle extends BaseBoxStyle {
  readonly tint?: PortableColor
}

export interface KeyboardShortcut {
  readonly key:
    | "return" | "escape" | "space"
    | "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9"
    | "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j" | "k" | "l" | "m"
    | "n" | "o" | "p" | "q" | "r" | "s" | "t" | "u" | "v" | "w" | "x" | "y" | "z"
  readonly modifiers?: ReadonlyArray<"command" | "option" | "control" | "shift">
}

export interface LabelModifierProps {
  readonly truncationMode?: "head" | "middle" | "tail" | undefined
  readonly multilineTextAlignment?: "leading" | "center" | "trailing" | undefined
  readonly lineSpacing?: number | undefined
  readonly bold?: boolean | undefined
  readonly italic?: boolean | undefined
  readonly monospaced?: boolean | undefined
  readonly textCase?: "uppercase" | "lowercase" | undefined
  readonly fontWeight?: "ultraLight" | "thin" | "light" | "regular" | "medium" | "semibold" | "bold" | "heavy" | "black" | undefined
  readonly fontDesign?: "default" | "monospaced" | "rounded" | "serif" | undefined
}

export interface PortableControl<Msg, Props, Events = object, R = never>
  extends View.ElementBuilder<Msg, R, Events>
{
  readonly "~With"?: PortableControl<Msg, Props, Events, R | this["~Add"]>
  prop<K extends keyof Props & string>(key: K, value: Props[K]): this
  prop(key: "accessibilityIdentifier", value: string): this
}

export interface PortableLayout<Msg, Props = object, Events = object, R = never>
  extends View.ContainerBuilder<Msg, R, Events>
{
  readonly "~With"?: PortableLayout<Msg, Props, Events, R | this["~Add"]>
  prop<K extends keyof Props & string>(key: K, value: Props[K]): this
  prop(key: "accessibilityIdentifier", value: string): this
}

export interface PortableSection<Msg, R = never> extends View.ContainerBuilder<Msg, R, object> {
  readonly "~With"?: PortableSection<Msg, R | this["~Add"]>
  prop(key: "title", value: string): this
}

export interface PortableSheet<Msg, R = never>
  extends View.ContainerBuilder<Msg, R, { readonly dismissed: undefined }>
{
  readonly "~With"?: PortableSheet<Msg, R | this["~Add"]>
  prop(key: "isPresented", value: boolean | undefined): this
  prop(key: "presentationDetents", value: ReadonlyArray<"medium" | "large"> | undefined): this
}

export interface PortablePopover<Msg, R = never>
  extends View.ContainerBuilder<Msg, R, { readonly dismissed: undefined }>
{
  readonly "~With"?: PortablePopover<Msg, R | this["~Add"]>
  prop(key: "isPresented", value: boolean | undefined): this
  prop(key: "arrowEdge", value: "top" | "bottom" | "leading" | "trailing" | undefined): this
}

export interface PortableTags<Msg> {
  readonly stack: PortableLayout<Msg, {
    readonly style?: StackStyle | undefined
    readonly disabled?: boolean | undefined
    readonly scrollAnchor?: string | undefined
  }>
  readonly row: PortableLayout<Msg, {
    readonly style?: RowStyle | undefined
    readonly disabled?: boolean | undefined
    readonly contextMenu?: ReadonlyArray<{ readonly id: string; readonly title: string }> | undefined
  }, {
    readonly mouseenter: undefined
    readonly mouseleave: undefined
    readonly contextAction: string
  }>
  readonly zStack: PortableLayout<Msg, {
    readonly style?: ZStackStyle | undefined
    readonly disabled?: boolean | undefined
  }>
  readonly scroll: PortableLayout<Msg, {
    readonly style?: BaseBoxStyle | undefined
    readonly axis?: "vertical" | "horizontal" | undefined
    readonly scrollIndicators?: "automatic" | "hidden" | "never" | "visible" | undefined
    readonly followBottom?: boolean | undefined
    readonly scrollTo?: { readonly anchor: string; readonly sequence: number } | undefined
  }>
  readonly list: PortableLayout<Msg, {
    readonly style?: BaseBoxStyle | undefined
    readonly rowIDs?: ReadonlyArray<string> | undefined
    readonly selection?: string | undefined
    readonly disabled?: boolean | undefined
  }, {
    readonly select: string | null
  }>
  readonly section: PortableSection<Msg>
  readonly groupBox: PortableLayout<Msg, {
    readonly title: string
    readonly style?: BaseBoxStyle | undefined
    readonly disabled?: boolean | undefined
  }>
  readonly untitledGroupBox: PortableLayout<Msg, {
    readonly style?: BaseBoxStyle | undefined
    readonly disabled?: boolean | undefined
  }>
  readonly disclosureGroup: PortableLayout<Msg, {
    readonly title?: string | undefined
    readonly label?: "firstChild" | undefined
    readonly isExpanded?: boolean | undefined
    readonly style?: BaseBoxStyle | undefined
    readonly disabled?: boolean | undefined
  }, {
    readonly change: boolean
  }>
  readonly tabView: PortableLayout<Msg, {
    readonly style?: BaseBoxStyle | undefined
    readonly tabs?: ReadonlyArray<{ readonly id: string; readonly title: string; readonly systemImage?: string }> | undefined
    readonly selection?: string | undefined
  }, {
    readonly select: string
  }>
  readonly sheet: PortableSheet<Msg>
  readonly popover: PortablePopover<Msg>
  readonly button: PortableLayout<Msg, LabelModifierProps & {
    readonly title?: string | undefined
    readonly style?: TintableStyle | undefined
    readonly buttonStyle?: "accessoryBar" | "accessoryBarAction" | "automatic" | "bordered" | "borderedProminent" | "borderless" | "link" | "plain" | undefined
    readonly controlSize?: "mini" | "small" | "regular" | "large" | "extraLarge" | undefined
    readonly role?: "cancel" | "destructive" | undefined
    readonly disabled?: boolean | undefined
    readonly focused?: boolean | undefined
    readonly help?: string | undefined
    readonly accessibilityLabel?: string | undefined
    readonly accessibilityHint?: string | undefined
    readonly keyboardShortcut?: KeyboardShortcut | undefined
  }, {
    readonly press: undefined
  }>
  readonly label: PortableControl<Msg, LabelModifierProps & {
    readonly value: string
    readonly style?: TextElementStyle | undefined
    readonly fontSize?: number | undefined
    readonly fontFamily?: string | undefined
    readonly lineLimit?: number | null | undefined
    readonly textSelectable?: boolean | undefined
    readonly accessibilityHeading?: boolean | undefined
    readonly accessibilityHint?: string | undefined
    readonly scrollAnchor?: string | undefined
  }>
  readonly labeledContent: PortableControl<Msg, {
    readonly title: string
    readonly value?: string | undefined
    readonly labelsHidden?: boolean | undefined
    readonly style?: BaseBoxStyle | undefined
  }>
  readonly symbolLabel: PortableControl<Msg, {
    readonly title: string
    readonly systemImage: string
    readonly style?: TextElementStyle | undefined
    readonly accessibilityHint?: string | undefined
  }>
  readonly symbolImage: PortableControl<Msg, {
    readonly systemName: string
    readonly style?: TextElementStyle | undefined
    readonly symbolRenderingMode?: "monochrome" | "hierarchical" | "multicolor" | undefined
    readonly accessibilityLabel?: string | undefined
    readonly accessibilityHint?: string | undefined
  }>
  readonly markdown: PortableControl<Msg, {
    readonly source: string | undefined
    readonly style?: TextElementStyle | undefined
  }>
  readonly textField: PortableControl<Msg, {
    readonly value?: string | undefined
    readonly placeholder?: string | undefined
    readonly style?: BaseBoxStyle | undefined
    readonly textFieldStyle?: "automatic" | "plain" | "roundedBorder" | "squareBorder" | undefined
    readonly controlSize?: "mini" | "small" | "regular" | "large" | "extraLarge" | undefined
    readonly submitLabel?: "continue" | "done" | "go" | "join" | "next" | "return" | "route" | "search" | "send" | undefined
    readonly disabled?: boolean | undefined
    readonly focused?: boolean | undefined
    readonly accessibilityLabel?: string | undefined
  }, {
    readonly change: string
    readonly submit: string
  }>
  readonly checkbox: PortableControl<Msg, LabelModifierProps & {
    readonly title?: string | undefined
    readonly checked?: boolean | undefined
    readonly style?: TintableStyle | undefined
    readonly toggleStyle?: "automatic" | "button" | "checkbox" | "switch" | undefined
    readonly controlSize?: "mini" | "small" | "regular" | "large" | "extraLarge" | undefined
    readonly disabled?: boolean | undefined
    readonly focused?: boolean | undefined
    readonly accessibilityLabel?: string | undefined
    readonly accessibilityHint?: string | undefined
    readonly keyboardShortcut?: KeyboardShortcut | undefined
  }, {
    readonly change: boolean
  }>
  readonly progress: PortableControl<Msg, {
    readonly title?: string | undefined
    readonly value?: number | undefined
    readonly total?: number | undefined
    readonly progressViewStyle?: "automatic" | "circular" | "linear" | undefined
    readonly controlSize?: "mini" | "small" | "regular" | "large" | "extraLarge" | undefined
    readonly style?: BaseBoxStyle | undefined
  }>
  readonly divider: PortableControl<Msg, {
    readonly style?: BaseBoxStyle | undefined
  }>
  readonly spacer: PortableControl<Msg, {
    readonly style?: BaseBoxStyle | undefined
    readonly minLength?: number | undefined
  }>
}

export interface PortableElements extends View.Elements {
  readonly Tags: PortableTags<this["Msg"]>
  readonly Host: never
}

export const PORTABLE_VOCABULARY_NAME = "obelisk-ui"

export const portableVocabulary: View.Vocabulary<PortableElements> = {
  name: PORTABLE_VOCABULARY_NAME,
  tags: {
    stack: new View.ContainerBuilder("stack"),
    row: new View.ContainerBuilder("row"),
    zStack: new View.ContainerBuilder("zStack"),
    scroll: new View.ContainerBuilder("scroll"),
    list: new View.ContainerBuilder("list"),
    section: new View.ContainerBuilder("section"),
    groupBox: new View.ContainerBuilder("groupBox"),
    untitledGroupBox: new View.ContainerBuilder("untitledGroupBox"),
    disclosureGroup: new View.ContainerBuilder("disclosureGroup"),
    tabView: new View.ContainerBuilder("tabView"),
    sheet: new View.ContainerBuilder("sheet"),
    popover: new View.ContainerBuilder("popover"),
    button: new View.ContainerBuilder("button"),
    label: new View.ElementBuilder("label"),
    labeledContent: new View.ElementBuilder("labeledContent"),
    symbolLabel: new View.ElementBuilder("symbolLabel"),
    symbolImage: new View.ElementBuilder("symbolImage"),
    markdown: new View.ElementBuilder("markdown"),
    textField: new View.ElementBuilder("textField"),
    checkbox: new View.ElementBuilder("checkbox"),
    progress: new View.ElementBuilder("progress"),
    divider: new View.ElementBuilder("divider"),
    spacer: new View.ElementBuilder("spacer")
  },
  textParents: []
}

export const ui = Component.withElements(portableVocabulary)
