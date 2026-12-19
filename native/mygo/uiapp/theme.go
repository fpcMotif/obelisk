// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/markdown"
)

// Obelisk Obsidian semantic color constants (WCAG AA+ on #0a0b14 and #11131f).
var (
	colorCanvas        = s.Hex("#0a0b14")
	colorSurface       = s.Hex("#11131f")
	colorSurfaceHover  = s.Hex("#181b2c")
	colorSurfacePress  = s.Hex("#21253a")
	colorElevated      = s.Hex("#151828")
	colorCodeBg        = s.Hex("#0d0f1a")
	colorBorder        = s.Hex("#252a40")
	colorBorderStrong  = s.Hex("#383f5e")
	colorText          = s.Hex("#edf0ff")
	colorTextMuted     = s.Hex("#9ba3c2")
	colorAccent        = s.Hex("#a78bfa")
	colorLavender      = s.Hex("#c4b5fd")
	colorAccentPressed = s.Hex("#8b5cf6")
	colorAccentInk     = s.Hex("#0a0b14")
	colorInactiveAcc   = s.Hex("#474d6b")
	colorDanger        = s.Hex("#f87171")
	colorWarn          = s.Hex("#fbbf24")
	colorSuccess       = s.Hex("#4ade80")
	colorSky           = s.Hex("#38bdf8")

	colorAccentSoft    = s.RGBA(167, 139, 250, 0.14)
	colorAccentBorder  = s.RGBA(167, 139, 250, 0.34)
	colorUserBg        = s.RGBA(167, 139, 250, 0.08)
	colorUserBorder    = s.RGBA(167, 139, 250, 0.26)
	colorSystemBg      = s.RGBA(155, 163, 194, 0.08)
	colorSystemBorder  = s.RGBA(155, 163, 194, 0.24)
	colorDangerSoft    = s.RGBA(248, 113, 113, 0.14)
	colorDangerBorder  = s.RGBA(248, 113, 113, 0.36)
	colorWarnSoft      = s.RGBA(251, 191, 36, 0.12)
	colorWarnBorder    = s.RGBA(251, 191, 36, 0.34)
	colorSuccessSoft   = s.RGBA(74, 222, 128, 0.12)
	colorSuccessBorder = s.RGBA(74, 222, 128, 0.34)
	colorSkySoft       = s.RGBA(56, 189, 248, 0.12)
	colorSkyBorder     = s.RGBA(56, 189, 248, 0.34)
)

// ObeliskTheme returns the Obsidian dark theme shared across Obelisk's native UI.
func ObeliskTheme() *ui.Theme {
	return &ui.Theme{
		Dark:            true,
		Background:      colorCanvas,
		Surface:         colorSurface,
		SurfaceHover:    colorSurfaceHover,
		SurfacePressed:  colorSurfacePress,
		Border:          colorBorder,
		BorderStrong:    colorBorderStrong,
		Text:            colorText,
		TextMuted:       colorTextMuted,
		Accent:          colorAccent,
		AccentHover:     colorLavender,
		AccentPressed:   colorAccentPressed,
		AccentText:      colorAccentInk,
		InactiveAccent:  colorInactiveAcc,
		Danger:          colorDanger,
		Warning:         colorWarn,
		Success:         colorSuccess,
		Selection:       s.RGBA(167, 139, 250, 0.24),
		Focus:           s.RGBA(167, 139, 250, 0.72),
		FocusRingWidth:  2,
		FocusRingOffset: 1,
		Scrollbar:       s.RGBA(237, 240, 255, 0.22),
		Inverse:         colorText,
		InverseText:     colorCanvas,
		Radius:          6,
		FontSize:        13,
		Spacing:         4,
	}
}

// Package-level interned style bundles (compiled once as 4-byte IDs by MyGo).
var (
	styleRoot = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(s.Palette.Background),
		s.TextColor(s.Palette.Text),
	)
	styleFill = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
	)
	styleGrowFill = s.Of(
		s.Grow(1),
		s.MinWidth(0),
		s.MinHeight(0),
	)
	styleSidebarShell = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(s.Palette.Surface),
		s.BorderWidth(0, 1, 0, 0),
		s.BorderColor(s.Palette.Border),
	)
	styleSidebarBrand = s.Of(
		s.Padding(14, 14, 10, 14),
		s.Gap(2),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(s.Palette.Border),
		s.NoShrink(true),
	)
	styleBrandRow = s.Of(
		s.Gap(8),
		s.Align(s.Center),
	)
	styleBrandMark = s.Of(
		s.FontSize(14),
		s.FontWeight(s.Bold),
		s.TextColor(s.Palette.Accent),
		s.NoWrap(true),
	)
	styleBrandTitle = s.Of(
		s.FontSize(13),
		s.FontWeight(s.Bold),
		s.LetterSpacing(0.8),
		s.TextColor(s.Palette.Text),
		s.NoWrap(true),
	)
	styleSidebarList = s.Of(
		s.Grow(1),
		s.Width(s.Fill),
		s.Background(s.Transparent),
		s.Padding(8, 8, 8, 8),
	)
	styleSidebarFooter = s.Of(
		s.Padding(10, 12, 12, 12),
		s.Gap(8),
		s.BorderWidth(1, 0, 0, 0),
		s.BorderColor(s.Palette.Border),
		s.NoShrink(true),
	)
	styleStatusPill = s.Of(
		s.Padding(6, 8),
		s.Gap(6),
		s.Radius(6),
		s.Background(colorElevated),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.Border),
	)
	styleStatusDotOK = s.Of(
		s.Width(8),
		s.Height(8),
		s.Radius(999),
		s.Background(s.Palette.Success),
		s.NoShrink(true),
	)
	styleStatusDotWarn = s.Of(
		s.Width(8),
		s.Height(8),
		s.Radius(999),
		s.Background(s.Palette.Warning),
		s.NoShrink(true),
	)

	stylePaneColumn = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(s.Palette.Background),
		s.MinWidth(0),
		s.MinHeight(0),
	)
	styleCataloguePane = s.Of(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Background(colorSurface),
		s.MinWidth(0),
		s.MinHeight(0),
	)
	stylePaneHeader = s.Of(
		s.Padding(12, 14),
		s.Gap(8),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(s.Palette.Border),
		s.NoShrink(true),
	)
	styleToolbar = s.Of(
		s.Padding(10, 12),
		s.Gap(8),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(s.Palette.Border),
		s.NoShrink(true),
	)
	styleFilterRow = s.Of(
		s.Gap(6),
		s.Wrap(true),
		s.Align(s.Center),
	)
	styleActionRow = s.Of(
		s.Gap(8),
		s.Wrap(true),
		s.Align(s.Center),
	)

	// Typography bundles.
	styleTitleLG = s.Of(
		s.FontSize(17),
		s.FontWeight(s.Semibold),
		s.TextColor(s.Palette.Text),
	)
	styleTitleMD = s.Of(
		s.FontSize(14),
		s.FontWeight(s.Semibold),
		s.TextColor(s.Palette.Text),
	)
	styleSectionLabel = s.Of(
		s.FontSize(11),
		s.FontWeight(s.Semibold),
		s.LetterSpacing(0.5),
		s.TextColor(s.Palette.TextMuted),
	)
	styleMutedSM = s.Of(
		s.FontSize(12),
		s.TextColor(s.Palette.TextMuted),
	)
	styleMutedXS = s.Of(
		s.FontSize(11),
		s.TextColor(s.Palette.TextMuted),
	)
	styleRowTitle = s.Of(
		s.FontSize(13),
		s.FontWeight(s.Medium),
		s.TextColor(s.Palette.Text),
		s.SingleLine(true),
	)
	styleRowMeta = s.Of(
		s.FontSize(12),
		s.TextColor(s.Palette.TextMuted),
		s.SingleLine(true),
	)
	styleRowNum = s.Of(
		s.Font("monospace"),
		s.FontSize(11.5),
		s.TextColor(s.Palette.TextMuted),
		s.NoWrap(true),
	)
	styleSnippet = s.Of(
		s.FontSize(11),
		s.TextColor(colorLavender),
		s.SingleLine(true),
	)
	styleMonoSM = s.Of(
		s.Font("monospace"),
		s.FontSize(12),
		s.TextColor(s.Palette.Text),
	)
	styleMonoXS = s.Of(
		s.Font("monospace"),
		s.FontSize(11),
		s.TextColor(s.Palette.TextMuted),
	)

	// Badges (always paired with explicit text labels, never color alone).
	styleBadgeBase = s.Of(
		s.Padding(2, 7),
		s.Radius(999),
		s.FontSize(11),
		s.FontWeight(s.Medium),
		s.NoWrap(true),
		s.NoShrink(true),
		s.BorderWidth(1),
	)
	styleBadgeNeutral = s.Of(
		styleBadgeBase,
		s.Background(colorElevated),
		s.BorderColor(colorBorder),
		s.TextColor(colorTextMuted),
	)
	styleBadgeAccent = s.Of(
		styleBadgeBase,
		s.Background(colorAccentSoft),
		s.BorderColor(colorAccentBorder),
		s.TextColor(colorLavender),
	)
	styleBadgeSuccess = s.Of(
		styleBadgeBase,
		s.Background(colorSuccessSoft),
		s.BorderColor(colorSuccessBorder),
		s.TextColor(colorSuccess),
	)
	styleBadgeWarn = s.Of(
		styleBadgeBase,
		s.Background(colorWarnSoft),
		s.BorderColor(colorWarnBorder),
		s.TextColor(colorWarn),
	)
	styleBadgeDanger = s.Of(
		styleBadgeBase,
		s.Background(colorDangerSoft),
		s.BorderColor(colorDangerBorder),
		s.TextColor(colorDanger),
	)
	styleBadgeSky = s.Of(
		styleBadgeBase,
		s.Background(colorSkySoft),
		s.BorderColor(colorSkyBorder),
		s.TextColor(colorSky),
	)

	// Session detail timeline & cards.
	styleBreadcrumbBar = s.Of(
		s.Padding(8, 14),
		s.Gap(10),
		s.Align(s.Center),
		s.Background(colorSkySoft),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(colorSkyBorder),
		s.NoShrink(true),
	)
	styleSubagentStrip = s.Of(
		s.Padding(8, 14),
		s.Gap(8),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(s.Palette.Border),
		s.Background(colorSurface),
		s.NoShrink(true),
	)
	styleSummaryStrip = s.Of(
		s.Padding(8, 14),
		s.Gap(6),
		s.BorderWidth(0, 0, 1, 0),
		s.BorderColor(s.Palette.Border),
		s.Background(colorElevated),
		s.NoShrink(true),
	)
	styleSummaryCard = s.Of(
		s.Padding(8, 10),
		s.Gap(4),
		s.Radius(6),
		s.Background(colorSurface),
		s.BorderWidth(1),
		s.BorderColor(colorAccentBorder),
	)
	styleTimelineRowWrap = s.Of(
		s.Padding(6, 14),
		s.Width(s.Fill),
	)
	styleMsgCardBase = s.Of(
		s.Width(s.Fill),
		s.Padding(12, 14),
		s.Gap(8),
		s.Radius(8),
		s.BorderWidth(1),
	)
	styleMsgCardUser = s.Of(
		styleMsgCardBase,
		s.Background(colorUserBg),
		s.BorderColor(colorUserBorder),
	)
	styleMsgCardAsst = s.Of(
		styleMsgCardBase,
		s.Background(colorSurface),
		s.BorderColor(colorBorder),
	)
	styleMsgCardSystem = s.Of(
		styleMsgCardBase,
		s.Background(colorSystemBg),
		s.BorderColor(colorSystemBorder),
	)
	styleMsgHeaderRow = s.Of(
		s.Gap(8),
		s.Wrap(true),
		s.Align(s.Center),
	)
	styleDisclosureTrigger = s.Of(
		s.Padding(5, 8),
		s.Gap(6),
		s.Radius(6),
		s.Align(s.Center),
		s.Background(colorElevated),
		s.BorderWidth(1),
		s.BorderColor(colorBorder),
		s.Hover(s.Background(colorSurfaceHover)),
		s.Pressed(s.Background(colorSurfacePress)),
		s.AlignSelf(s.Start),
	)
	styleThinkingPanel = s.Of(
		s.Padding(8, 10),
		s.Radius(6),
		s.Background(colorWarnSoft),
		s.BorderWidth(1),
		s.BorderColor(colorWarnBorder),
	)
	styleSkillPanel = s.Of(
		s.Padding(10, 12),
		s.Radius(6),
		s.Background(colorAccentSoft),
		s.BorderWidth(1),
		s.BorderColor(colorAccentBorder),
	)

	// Tool call cards, diffs, terminals, and workflows.
	styleToolCard = s.Of(
		s.Width(s.Fill),
		s.Padding(10, 12),
		s.Gap(8),
		s.Radius(7),
		s.Background(colorElevated),
		s.BorderWidth(1),
		s.BorderColor(colorBorder),
	)
	styleToolCardErr = s.Of(
		styleToolCard,
		s.BorderColor(colorDangerBorder),
	)
	styleToolHeaderRow = s.Of(
		s.Gap(8),
		s.Wrap(true),
		s.Align(s.Center),
	)
	styleCodeBlock = s.Of(
		s.Width(s.Fill),
		s.Padding(8, 10),
		s.Radius(6),
		s.Background(colorCodeBg),
		s.BorderWidth(1),
		s.BorderColor(colorBorder),
		s.Gap(2),
	)
	styleCodeBlockErr = s.Of(
		styleCodeBlock,
		s.BorderColor(colorDangerBorder),
		s.Background(s.RGBA(248, 113, 113, 0.08)),
	)
	styleTerminalCmd = s.Of(
		s.Font("monospace"),
		s.FontSize(12),
		s.FontWeight(s.Semibold),
		s.TextColor(colorSky),
	)
	styleDiffRowBase = s.Of(
		s.Width(s.Fill),
		s.Gap(8),
		s.Padding(1, 6),
		s.Align(s.Start),
	)
	styleDiffRowAdd = s.Of(
		styleDiffRowBase,
		s.Background(colorSuccessSoft),
	)
	styleDiffRowDel = s.Of(
		styleDiffRowBase,
		s.Background(colorDangerSoft),
	)
	styleDiffRowCtx = s.Of(
		styleDiffRowBase,
	)
	styleDiffNum = s.Of(
		s.Font("monospace"),
		s.FontSize(11),
		s.Width(68),
		s.NoShrink(true),
		s.NoWrap(true),
		s.TextColor(colorTextMuted),
	)
	styleDiffTextAdd = s.Of(
		s.Font("monospace"),
		s.FontSize(11.5),
		s.TextColor(colorSuccess),
		s.Grow(1),
		s.MinWidth(0),
	)
	styleDiffTextDel = s.Of(
		s.Font("monospace"),
		s.FontSize(11.5),
		s.TextColor(colorDanger),
		s.Grow(1),
		s.MinWidth(0),
	)
	styleDiffTextCtx = s.Of(
		s.Font("monospace"),
		s.FontSize(11.5),
		s.TextColor(colorText),
		s.Grow(1),
		s.MinWidth(0),
	)
	styleSubagentCard = s.Of(
		s.Padding(8, 10),
		s.Gap(8),
		s.Radius(6),
		s.Align(s.Center),
		s.Background(colorSkySoft),
		s.BorderWidth(1),
		s.BorderColor(colorSkyBorder),
	)
	styleWorkflowCard = s.Of(
		s.Padding(8, 10),
		s.Gap(6),
		s.Radius(6),
		s.Background(colorWarnSoft),
		s.BorderWidth(1),
		s.BorderColor(colorWarnBorder),
	)
	styleWorkflowAgentRow = s.Of(
		s.Padding(4, 8),
		s.Gap(8),
		s.Radius(4),
		s.Align(s.Center),
		s.Background(colorSurface),
		s.BorderWidth(1),
		s.BorderColor(colorBorder),
	)

	// Cards, metadata grids, empty states, and compact controls.
	styleCard = s.Of(
		s.Width(s.Fill),
		s.Padding(12, 14),
		s.Gap(8),
		s.Radius(8),
		s.Background(colorSurface),
		s.BorderWidth(1),
		s.BorderColor(colorBorder),
	)
	styleMetaRow = s.Of(
		s.Width(s.Fill),
		s.Gap(12),
		s.Align(s.Start),
		s.Padding(1, 0),
	)
	styleMetaKey = s.Of(
		s.Width(144),
		s.NoShrink(true),
		s.FontSize(12),
		s.FontWeight(s.Medium),
		s.TextColor(colorTextMuted),
	)
	styleMetaVal = s.Of(
		s.Grow(1),
		s.MinWidth(0),
		s.Font("monospace"),
		s.FontSize(12),
		s.TextColor(colorText),
	)
	styleEmptyBox = s.Of(
		s.Grow(1),
		s.Width(s.Fill),
		s.Padding(28),
		s.Gap(10),
		s.Align(s.Center),
		s.Justify(s.Center),
	)
	styleCompactBtn = s.Of(
		s.Padding(4, 10),
		s.FontSize(12),
	)
	styleSettingsScroll = s.Of(
		s.Grow(1),
		s.Width(s.Fill),
	)
	styleSettingsInner = s.Of(
		s.Width(s.Fill),
		s.MaxWidth(880),
		s.Padding(16, 20),
		s.Gap(12),
	)
	styleStatusBanner = s.Of(
		s.Padding(8, 12),
		s.Radius(6),
		s.Background(colorAccentSoft),
		s.BorderWidth(1),
		s.BorderColor(colorAccentBorder),
	)
)

func obeliskMarkdownOptions() markdown.Options {
	return markdown.Options{
		PreserveLineBreaks: true,
		WrapCode:           true,
		Theme: &markdown.Theme{
			FontSize:            13,
			CodeFont:            "monospace",
			LineHeight:          1.5,
			CodeLineHeight:      1.4,
			Text:                s.Palette.Text,
			Muted:               s.Palette.TextMuted,
			Link:                s.Palette.Accent,
			Strong:              s.Palette.Text,
			Code:                colorLavender,
			CodeBackground:      s.RGBA(167, 139, 250, 0.12),
			CodeBlockBackground: colorCodeBg,
			CodeBlockBorder:     colorBorder,
			QuoteBar:            colorAccentBorder,
			QuoteText:           s.Palette.TextMuted,
			Rule:                colorBorder,
			TableBorder:         colorBorder,
			TableHeader:         colorElevated,
		},
	}
}
