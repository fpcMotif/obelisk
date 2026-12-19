// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package tui

import (
	"image/color"

	"charm.land/bubbles/v2/textinput"
	"charm.land/lipgloss/v2"
)

// Obelisk Obsidian color tokens derived from app/src/renderer/styles/base.css.
// Every semantic state is always paired with explicit text labels or glyphs,
// never communicated by color alone (WCAG AA contrast target).
var (
	ColorBg          = lipgloss.Color("#0a0b14")
	ColorBg2         = lipgloss.Color("#11131f")
	ColorSurface     = lipgloss.Color("#16192a")
	ColorSurfaceHi   = lipgloss.Color("#1e2238")
	ColorSurfaceSel  = lipgloss.Color("#252345")
	ColorBorderDim   = lipgloss.Color("#2a2f4a")
	ColorBorderSoft  = lipgloss.Color("#3b4166")
	ColorBorderFocus = lipgloss.Color("#a78bfa")

	ColorText     = lipgloss.Color("#edf0ff")
	ColorTextSub  = lipgloss.Color("#c5cbe3")
	ColorMuted    = lipgloss.Color("#949bb8")
	ColorFaint    = lipgloss.Color("#59607a")

	ColorAccent     = lipgloss.Color("#a78bfa")
	ColorAccentSoft = lipgloss.Color("#c4b5fd")
	ColorAccentDim  = lipgloss.Color("#2c244d")
	ColorUserBg     = lipgloss.Color("#18162c")
	ColorAsstBg     = lipgloss.Color("#11131f")

	ColorEmerald   = lipgloss.Color("#4ade80")
	ColorEmeraldBg = lipgloss.Color("#0f2b1e")
	ColorCoral     = lipgloss.Color("#f87171")
	ColorCoralBg   = lipgloss.Color("#2f151b")
	ColorAmber     = lipgloss.Color("#fbbf24")
	ColorAmberBg   = lipgloss.Color("#2c210f")
	ColorSky       = lipgloss.Color("#38bdf8")
	ColorSkyBg     = lipgloss.Color("#102436")
	ColorIndigo    = lipgloss.Color("#818cf8")
	ColorIndigoBg  = lipgloss.Color("#1b1f3b")
)

// Theme holds the complete Lip Gloss v2 design system for Obelisk TUI.
type Theme struct {
	// Top chrome
	BrandMark   lipgloss.Style
	BrandName   lipgloss.Style
	TabActive   lipgloss.Style
	TabInactive lipgloss.Style
	TabKey      lipgloss.Style
	HeaderMeta  lipgloss.Style
	WALOk       lipgloss.Style
	WALPulse    lipgloss.Style
	WALMissing  lipgloss.Style
	Chip        lipgloss.Style
	ChipActive  lipgloss.Style
	ChipWarn    lipgloss.Style
	ChipSky     lipgloss.Style
	Hairline    lipgloss.Style

	// Panes & Cards
	PaneActive   lipgloss.Style
	PaneInactive lipgloss.Style
	PaneTitle    lipgloss.Style
	PaneTitleDim lipgloss.Style
	PaneCount    lipgloss.Style
	Card         lipgloss.Style
	CardAccent   lipgloss.Style
	CardWarn     lipgloss.Style
	CardSky      lipgloss.Style

	// List rows
	RowCursor       lipgloss.Style
	RowSelected     lipgloss.Style
	RowTitle        lipgloss.Style
	RowTitleSel     lipgloss.Style
	RowMeta         lipgloss.Style
	RowBadge        lipgloss.Style
	SnippetText     lipgloss.Style
	SnippetMatch    lipgloss.Style
	StatusActive    lipgloss.Style
	StatusArchived  lipgloss.Style

	// Session detail timeline
	Breadcrumb      lipgloss.Style
	UserBadge       lipgloss.Style
	AsstBadge       lipgloss.Style
	SystemBadge     lipgloss.Style
	MetaText        lipgloss.Style
	BodyText        lipgloss.Style
	BodyHeading     lipgloss.Style
	BodyCode        lipgloss.Style
	BodyQuote       lipgloss.Style
	ThinkingHeader  lipgloss.Style
	ThinkingBar     lipgloss.Style
	ThinkingText    lipgloss.Style
	SkillHeader     lipgloss.Style
	SkillCard       lipgloss.Style
	SummaryHeader   lipgloss.Style
	SummaryCard     lipgloss.Style

	// Tool call cards
	ToolHeader      lipgloss.Style
	ToolArg         lipgloss.Style
	ToolOkBadge     lipgloss.Style
	ToolErrBadge    lipgloss.Style
	ToolBox         lipgloss.Style
	ToolErrBox      lipgloss.Style
	TermPrompt      lipgloss.Style
	TermCommand     lipgloss.Style
	TermOutput      lipgloss.Style
	DiffAdd         lipgloss.Style
	DiffDel         lipgloss.Style
	DiffCtx         lipgloss.Style
	DiffGutter      lipgloss.Style
	DiffStatAdd     lipgloss.Style
	DiffStatDel     lipgloss.Style
	SubagentCard    lipgloss.Style
	SubagentTitle   lipgloss.Style
	WorkflowCard    lipgloss.Style
	WorkflowTitle   lipgloss.Style

	// Key/value & Settings
	FieldLabel      lipgloss.Style
	FieldValue      lipgloss.Style
	FieldCode       lipgloss.Style
	OKBadge         lipgloss.Style
	WarnBadge       lipgloss.Style
	ErrBadge        lipgloss.Style
	InfoBadge       lipgloss.Style

	// Footer & Modals
	FooterKey       lipgloss.Style
	FooterLabel     lipgloss.Style
	FooterSep       lipgloss.Style
	ToastOK         lipgloss.Style
	ToastErr        lipgloss.Style
	ToastInfo       lipgloss.Style
	ModalBox        lipgloss.Style
	ModalTitle      lipgloss.Style
	ModalSection    lipgloss.Style
	SearchHint      lipgloss.Style
	SearchActiveBar lipgloss.Style
	EmptyState      lipgloss.Style

	// TextInput styles
	SearchInput textinput.Styles
}

// DefaultTheme builds Obelisk's Obsidian Lip Gloss v2 design system.
func DefaultTheme() Theme {
	searchStyles := textinput.DefaultDarkStyles()
	searchStyles.Focused.Prompt = lipgloss.NewStyle().Foreground(ColorAccent).Bold(true)
	searchStyles.Focused.Text = lipgloss.NewStyle().Foreground(ColorText)
	searchStyles.Focused.Placeholder = lipgloss.NewStyle().Foreground(ColorFaint)
	searchStyles.Blurred.Prompt = lipgloss.NewStyle().Foreground(ColorMuted)
	searchStyles.Blurred.Text = lipgloss.NewStyle().Foreground(ColorTextSub)
	searchStyles.Blurred.Placeholder = lipgloss.NewStyle().Foreground(ColorFaint)
	searchStyles.Cursor.Color = ColorAccentSoft

	return Theme{
		BrandMark: lipgloss.NewStyle().
			Foreground(ColorAccent).
			Bold(true),
		BrandName: lipgloss.NewStyle().
			Foreground(ColorText).
			Bold(true),
		TabActive: lipgloss.NewStyle().
			Foreground(ColorText).
			Background(ColorAccentDim).
			Bold(true).
			Padding(0, 1),
		TabInactive: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Padding(0, 1),
		TabKey: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Bold(true),
		HeaderMeta: lipgloss.NewStyle().
			Foreground(ColorMuted),
		WALOk: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Background(ColorEmeraldBg).
			Bold(true).
			Padding(0, 1),
		WALPulse: lipgloss.NewStyle().
			Foreground(ColorBg).
			Background(ColorEmerald).
			Bold(true).
			Padding(0, 1),
		WALMissing: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Background(ColorAmberBg).
			Bold(true).
			Padding(0, 1),
		Chip: lipgloss.NewStyle().
			Foreground(ColorTextSub).
			Background(ColorSurface).
			Padding(0, 1),
		ChipActive: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorAccentDim).
			Bold(true).
			Padding(0, 1),
		ChipWarn: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Background(ColorAmberBg).
			Padding(0, 1),
		ChipSky: lipgloss.NewStyle().
			Foreground(ColorSky).
			Background(ColorSkyBg).
			Bold(true).
			Padding(0, 1),
		Hairline: lipgloss.NewStyle().
			Foreground(ColorBorderDim),

		PaneActive: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorBorderFocus).
			Padding(0, 1),
		PaneInactive: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorBorderDim).
			Padding(0, 1),
		PaneTitle: lipgloss.NewStyle().
			Foreground(ColorText).
			Bold(true),
		PaneTitleDim: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Bold(true),
		PaneCount: lipgloss.NewStyle().
			Foreground(ColorMuted),
		Card: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorBorderDim).
			Background(ColorBg2).
			Padding(0, 1),
		CardAccent: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorAccent).
			Background(ColorUserBg).
			Padding(0, 1),
		CardWarn: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorAmber).
			Background(ColorAmberBg).
			Padding(0, 1),
		CardSky: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorSky).
			Background(ColorSkyBg).
			Padding(0, 1),

		RowCursor: lipgloss.NewStyle().
			Foreground(ColorAccent).
			Bold(true),
		RowSelected: lipgloss.NewStyle().
			Background(ColorSurfaceSel),
		RowTitle: lipgloss.NewStyle().
			Foreground(ColorTextSub),
		RowTitleSel: lipgloss.NewStyle().
			Foreground(ColorText).
			Bold(true),
		RowMeta: lipgloss.NewStyle().
			Foreground(ColorMuted),
		RowBadge: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorSurfaceHi).
			Padding(0, 1),
		SnippetText: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Italic(true),
		SnippetMatch: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorAccentDim).
			Bold(true),
		StatusActive: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Bold(true),
		StatusArchived: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Bold(true),

		Breadcrumb: lipgloss.NewStyle().
			Foreground(ColorSky).
			Background(ColorSkyBg).
			Bold(true).
			Padding(0, 1),
		UserBadge: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorAccentDim).
			Bold(true).
			Padding(0, 1),
		AsstBadge: lipgloss.NewStyle().
			Foreground(ColorText).
			Background(ColorSurfaceHi).
			Bold(true).
			Padding(0, 1),
		SystemBadge: lipgloss.NewStyle().
			Foreground(ColorIndigo).
			Background(ColorIndigoBg).
			Bold(true).
			Padding(0, 1),
		MetaText: lipgloss.NewStyle().
			Foreground(ColorMuted),
		BodyText: lipgloss.NewStyle().
			Foreground(ColorText),
		BodyHeading: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Bold(true),
		BodyCode: lipgloss.NewStyle().
			Foreground(ColorSky).
			Background(ColorSurface),
		BodyQuote: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Italic(true),
		ThinkingHeader: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Background(ColorAmberBg).
			Bold(true).
			Padding(0, 1),
		ThinkingBar: lipgloss.NewStyle().
			Foreground(ColorAmber),
		ThinkingText: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Italic(true),
		SkillHeader: lipgloss.NewStyle().
			Foreground(ColorIndigo).
			Background(ColorIndigoBg).
			Bold(true).
			Padding(0, 1),
		SkillCard: lipgloss.NewStyle().
			Border(lipgloss.NormalBorder(), false, false, false, true).
			BorderForeground(ColorIndigo).
			PaddingLeft(1),
		SummaryHeader: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorIndigoBg).
			Bold(true).
			Padding(0, 1),
		SummaryCard: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorBorderSoft).
			Background(ColorBg2).
			Padding(0, 1),

		ToolHeader: lipgloss.NewStyle().
			Foreground(ColorSky).
			Bold(true),
		ToolArg: lipgloss.NewStyle().
			Foreground(ColorTextSub),
		ToolOkBadge: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Background(ColorEmeraldBg).
			Bold(true).
			Padding(0, 1),
		ToolErrBadge: lipgloss.NewStyle().
			Foreground(ColorCoral).
			Background(ColorCoralBg).
			Bold(true).
			Padding(0, 1),
		ToolBox: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorBorderSoft).
			Padding(0, 1),
		ToolErrBox: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorCoral).
			Padding(0, 1),
		TermPrompt: lipgloss.NewStyle().
			Foreground(ColorSky).
			Bold(true),
		TermCommand: lipgloss.NewStyle().
			Foreground(ColorText).
			Bold(true),
		TermOutput: lipgloss.NewStyle().
			Foreground(ColorTextSub),
		DiffAdd: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Background(ColorEmeraldBg),
		DiffDel: lipgloss.NewStyle().
			Foreground(ColorCoral).
			Background(ColorCoralBg),
		DiffCtx: lipgloss.NewStyle().
			Foreground(ColorMuted),
		DiffGutter: lipgloss.NewStyle().
			Foreground(ColorFaint),
		DiffStatAdd: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Bold(true),
		DiffStatDel: lipgloss.NewStyle().
			Foreground(ColorCoral).
			Bold(true),
		SubagentCard: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorSky).
			Background(ColorSkyBg).
			Padding(0, 1),
		SubagentTitle: lipgloss.NewStyle().
			Foreground(ColorSky).
			Bold(true),
		WorkflowCard: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorAmber).
			Background(ColorAmberBg).
			Padding(0, 1),
		WorkflowTitle: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Bold(true),

		FieldLabel: lipgloss.NewStyle().
			Foreground(ColorMuted),
		FieldValue: lipgloss.NewStyle().
			Foreground(ColorText),
		FieldCode: lipgloss.NewStyle().
			Foreground(ColorAccentSoft),
		OKBadge: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Background(ColorEmeraldBg).
			Bold(true).
			Padding(0, 1),
		WarnBadge: lipgloss.NewStyle().
			Foreground(ColorAmber).
			Background(ColorAmberBg).
			Bold(true).
			Padding(0, 1),
		ErrBadge: lipgloss.NewStyle().
			Foreground(ColorCoral).
			Background(ColorCoralBg).
			Bold(true).
			Padding(0, 1),
		InfoBadge: lipgloss.NewStyle().
			Foreground(ColorSky).
			Background(ColorSkyBg).
			Bold(true).
			Padding(0, 1),

		FooterKey: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Bold(true),
		FooterLabel: lipgloss.NewStyle().
			Foreground(ColorMuted),
		FooterSep: lipgloss.NewStyle().
			Foreground(ColorFaint),
		ToastOK: lipgloss.NewStyle().
			Foreground(ColorEmerald).
			Bold(true),
		ToastErr: lipgloss.NewStyle().
			Foreground(ColorCoral).
			Bold(true),
		ToastInfo: lipgloss.NewStyle().
			Foreground(ColorSky).
			Bold(true),
		ModalBox: lipgloss.NewStyle().
			Border(lipgloss.RoundedBorder()).
			BorderForeground(ColorAccent).
			Background(ColorBg2).
			Padding(1, 2),
		ModalTitle: lipgloss.NewStyle().
			Foreground(ColorText).
			Bold(true),
		ModalSection: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Bold(true),
		SearchHint: lipgloss.NewStyle().
			Foreground(ColorFaint),
		SearchActiveBar: lipgloss.NewStyle().
			Foreground(ColorAccentSoft).
			Background(ColorAccentDim).
			Padding(0, 1),
		EmptyState: lipgloss.NewStyle().
			Foreground(ColorMuted).
			Italic(true),

		SearchInput: searchStyles,
	}
}

// messageRail returns a left-accent card style for timeline messages.
func (t Theme) messageRail(accent color.Color, bg color.Color, width int) lipgloss.Style {
	s := lipgloss.NewStyle().
		Border(lipgloss.ThickBorder(), false, false, false, true).
		BorderForeground(accent).
		PaddingLeft(1).
		PaddingRight(1)
	if bg != nil {
		s = s.Background(bg)
	}
	if width > 0 {
		s = s.Width(width)
	}
	return s
}
