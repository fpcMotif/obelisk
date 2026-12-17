// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"fmt"
	"slices"
	"strconv"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/obelisk/native/mygo/store"
)

var sessionTableColumns = []ui.TableColumn{
	{Title: "Session", ID: "session", MinWidth: 165},
	{Title: "Project", ID: "project", Width: 80, MinWidth: 64},
	{Title: "Source", ID: "source", Width: 76, MinWidth: 64},
	{Title: "Msgs", ID: "messages", Width: 64, MinWidth: 54, Align: s.End},
	{Title: "Updated", ID: "updated", Width: 96, MinWidth: 80, Align: s.End},
}

func (a *App) sessionsWorkspace() {
	ui.Show(a.DBAvailable, func() {
		ui.Split(a.SessionsSplitWidth, a.sessionsCataloguePane, a.sessionDetailPane).
			Limits(ui.SplitLimits{FirstMin: 340, FirstMax: 700, SecondMin: 380}).
			Reset(492).
			Style(styleFill)
	}, func() {
		a.missingDatabaseView("Sessions")
	})
}

func (a *App) missingDatabaseView(section string) {
	ui.Column().Style(styleEmptyBox).Children(func() {
		ui.Column().Style(styleCard, s.MaxWidth(520), s.Align(s.Start)).Children(func() {
			ui.Text(section + " unavailable").Style(styleTitleMD)
			ui.Text("Obelisk could not find an indexed local database at the resolved path. Run obelisk --build to index local coding-agent sessions.").
				Style(styleMutedSM)
			ui.Text(func() string {
				return "Resolved DB path: " + fallbackDash(a.Settings.Get().Paths.DBPath)
			}).Style(styleMonoXS)
			ui.Show(func() bool { return a.DBMissingReason.Get() != "" }, func() {
				ui.Text(a.DBMissingReason).Style(styleMutedXS)
			})
			ui.Row().Style(styleActionRow).Children(func() {
				ui.PrimaryButton("Open Settings").OnClick(func() {
					a.ActiveTab.Set(TabSettings)
				})
				ui.Button("Retry").OnClick(func() {
					a.ReloadAll()
				})
			})
		})
	})
}

func (a *App) sessionsCataloguePane() {
	// Memo scoped to this pane so it disposes cleanly when switching tabs.
	sessionsMemo := ui.NewMemoFunc(func() []store.SessionSummary {
		return a.Sessions.Get()
	}, slices.Equal)

	ui.Column().Style(styleCataloguePane).Children(func() {
		// Pane header.
		ui.Row().Style(stylePaneHeader, s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
			ui.Text("Sessions").Style(styleTitleMD)
			ui.Text(func() string {
				shown := len(sessionsMemo.Get())
				total := a.TotalSessions.Get()
				if total == shown {
					if total == 1 {
						return "1 session"
					}
					return fmt.Sprintf("%d sessions", total)
				}
				return fmt.Sprintf("%d of %d", shown, total)
			}).Style(styleBadgeNeutral)
		})

		// Search & filter toolbar.
		ui.Column().Style(styleToolbar).Children(func() {
			ui.Row().Style(s.Gap(6), s.Align(s.Center)).Children(func() {
				ui.SearchField(a.SearchQuery).
					Placeholder("Search messages & sessions…").
					OnSubmit(func() { a.ReloadCatalogue() }).
					Label("Search sessions").
					Style(s.Grow(1), s.MinWidth(0))
				ui.Button("Refresh").
					Label("Refresh sessions").
					Style(styleCompactBtn).
					OnClick(func() { a.ReloadCatalogue() })
			})

			ui.Row().Style(styleFilterRow).Children(func() {
				ui.SelectNamed(a.SourceFilter, a.SourceOptions, formatSourceOption).
					Label("Source filter").
					Style(styleCompactBtn)

				ui.SelectNamed(a.ProjectFilter, a.ProjectOptions, formatProjectOption).
					Label("Project filter").
					Style(styleCompactBtn)

				ui.Button(func() string {
					if a.SortAscending.Get() {
						return "Oldest"
					}
					return "Newest"
				}).
					Label("Sort order").
					Style(styleCompactBtn).
					OnClick(func() {
						a.SortAscending.Set(!a.SortAscending.Peek())
					})

				ui.Toggle(a.IncludeQuiet, "Quiet").
					Label("Include quiet sessions").
					Style(styleCompactBtn)
			})
		})

		// Virtualized session catalogue table (or calm empty state).
		ui.Show(func() bool { return len(sessionsMemo.Get()) == 0 }, func() {
			ui.Column().Style(styleEmptyBox).Children(func() {
				ui.Text("No matching sessions").Style(styleTitleMD)
				ui.Text("Adjust the search query or source/project filters to view indexed sessions.").Style(styleMutedSM)
				ui.Button("Clear filters").Style(styleCompactBtn).OnClick(func() {
					a.SearchQuery.Set("")
					a.SourceFilter.Set("all")
					a.ProjectFilter.Set("all")
					a.IncludeQuiet.Set(false)
				})
			})
		}, func() {
			ui.Table(
				sessionsMemo,
				func(sess store.SessionSummary) string { return sess.ID },
				sessionTableColumns,
				renderSessionCell,
			).
				Select(a.SelectedSessionID).
				RowHeight(0).
				RowLabel(displaySessionTitle).
				OnActivate(func(sess store.SessionSummary) {
					a.ActiveSubagentID.Set("")
					a.SelectedSessionID.Set(sess.ID)
				}).
				Label("Sessions table").
				Style(styleGrowFill)
		})
	})
}

func renderSessionCell(sess store.SessionSummary, col int) {
	switch col {
	case 0:
		ui.Column().Style(s.Gap(2), s.MinWidth(0), s.Grow(1), s.Padding(2, 0)).Children(func() {
			ui.Text(displaySessionTitle(sess)).Style(styleRowTitle)
			if sess.MatchSnippet != "" {
				snippet := cleanMatchSnippet(sess.MatchSnippet)
				if sess.MatchCount > 0 {
					snippet = fmt.Sprintf("[%d] %s", sess.MatchCount, snippet)
				}
				ui.Text(snippet).Style(styleSnippet)
			} else if sess.GitBranch != "" {
				ui.Text(sess.GitBranch).Style(styleMutedXS, s.SingleLine(true))
			}
		})
	case 1:
		ui.Text(fallbackDash(sess.Project)).Style(styleRowMeta)
	case 2:
		// Display-only source badge; never control flow (ADR 0007).
		ui.Text(fallbackDash(sess.Source)).Style(styleBadgeNeutral)
	case 3:
		ui.Text(strconv.Itoa(sess.MessageCount)).Style(styleRowNum)
	case 4:
		ui.Text(formatShortTime(sess.DisplayTimestamp())).Style(styleRowMeta)
	}
}

func formatSourceOption(v string) string {
	if v == "" || v == "all" {
		return "All sources"
	}
	return v
}

func formatProjectOption(v string) string {
	if v == "" || v == "all" {
		return "All projects"
	}
	return v
}

func displaySessionTitle(sess store.SessionSummary) string {
	if strings.TrimSpace(sess.Title) != "" {
		return sess.Title
	}
	return "(Untitled session)"
}

func cleanMatchSnippet(raw string) string {
	collapsed := strings.Join(strings.Fields(raw), " ")
	if collapsed == "" {
		return ""
	}
	return collapsed
}
