// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/markdown"
	"github.com/fpcMotif/obelisk/native/mygo/store"
)

var memoryTableColumns = []ui.TableColumn{
	{Title: "Memory", ID: "memory", MinWidth: 160},
	{Title: "Project", ID: "project", Width: 88, MinWidth: 64},
	{Title: "Status", ID: "status", Width: 82, MinWidth: 68},
	{Title: "Updated", ID: "updated", Width: 84, MinWidth: 68, Align: s.End},
}

func (a *App) memoriesWorkspace() {
	ui.Show(a.DBAvailable, func() {
		ui.Split(a.MemoriesSplitWidth, a.memoriesListPane, a.memoryDetailPane).
			Limits(ui.SplitLimits{FirstMin: 320, FirstMax: 640, SecondMin: 380}).
			Reset(410).
			Style(styleFill)
	}, func() {
		a.missingDatabaseView("Memories")
	})
}

func (a *App) memoriesListPane() {
	memoriesMemo := ui.NewMemoFunc(func() []store.MemoryRecord {
		return a.Memories.Get()
	}, slices.Equal)

	ui.Column().Style(styleCataloguePane).Children(func() {
		// Header.
		ui.Row().Style(stylePaneHeader, s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
			ui.Text("Memories").Style(styleTitleMD)
			ui.Text(func() string {
				return fmt.Sprintf("%d active · %d archived", a.ActiveMemoriesCount.Get(), a.ArchivedMemoriesCount.Get())
			}).Style(styleBadgeNeutral)
		})

		// Filter toolbar: Active / Archived / All segmented + memories_fts search.
		ui.Column().Style(styleToolbar).Children(func() {
			ui.Segmented(a.memoryStatusIdx, "Active", "Archived", "All").
				FillEqually().
				Label("Memory status filter")

			ui.SearchField(a.MemorySearch).
				Placeholder("Search memories…").
				OnSubmit(func() { a.ReloadMemories() }).
				Label("Search memories").
				Style(s.Width(s.Fill))
		})

		// Virtualized memories table or calm empty state.
		ui.Show(func() bool { return len(memoriesMemo.Get()) == 0 }, func() {
			ui.Column().Style(styleEmptyBox).Children(func() {
				ui.Text("No memories in view").Style(styleTitleMD)
				ui.Text("Switch status filters or clear the search query to inspect stored memories.").Style(styleMutedSM)
			})
		}, func() {
			ui.Table(
				memoriesMemo,
				func(m store.MemoryRecord) string { return m.ID },
				memoryTableColumns,
				renderMemoryCell,
			).
				Select(a.SelectedMemoryID).
				RowHeight(0).
				RowLabel(memoryDisplayTitle).
				Label("Memories table").
				Style(styleGrowFill)
		})
	})
}

func renderMemoryCell(m store.MemoryRecord, col int) {
	switch col {
	case 0:
		ui.Column().Style(s.Gap(2), s.MinWidth(0), s.Grow(1), s.Padding(2, 0)).Children(func() {
			ui.Text(memoryDisplayTitle(m)).Style(styleRowTitle)
			if m.Path != "" {
				ui.Text(filepath.Base(m.Path)).Style(styleMonoXS, s.SingleLine(true))
			}
		})
	case 1:
		ui.Text(fallbackDash(m.Project)).Style(styleRowMeta)
	case 2:
		if m.DeletedAt != "" {
			ui.Text("Archived").Style(styleBadgeWarn)
		} else {
			ui.Text("Active").Style(styleBadgeSuccess)
		}
	case 3:
		ts := m.UpdatedAt
		if ts == "" {
			ts = m.CreatedAt
		}
		ui.Text(formatShortTime(ts)).Style(styleRowMeta)
	}
}

func (a *App) memoryDetailPane() {
	ui.Column().Style(stylePaneColumn).Children(func() {
		ui.Show(func() bool { return a.SelectedMemoryID.Get() == "" }, func() {
			ui.Column().Style(styleEmptyBox).Children(func() {
				ui.Text("Select a memory").Style(styleTitleMD)
				ui.Text("Inspect sync-ready metadata, provenance links, and full markdown content.").Style(styleMutedSM)
			})
		}, func() {
			ui.ScrollView().Style(styleGrowFill).Children(func() {
				ui.Column().Style(s.Padding(16, 20), s.Gap(14), s.Width(s.Fill)).Children(func() {
					// Title and status header.
					ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center), s.Gap(10)).Children(func() {
						ui.Text(func() string {
							return memoryDisplayTitle(a.SelectedMemory.Get())
						}).Style(styleTitleLG, s.Grow(1))

						ui.Show(func() bool { return a.SelectedMemory.Get().DeletedAt != "" }, func() {
							ui.Text("ARCHIVED").Style(styleBadgeWarn)
						}, func() {
							ui.Text("ACTIVE").Style(styleBadgeSuccess)
						})
					})

					// Provenance bar with direct jump to source session.
					ui.Row().Style(styleCard, s.Direction(s.Horizontal), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
						ui.Column().Style(s.Grow(1), s.MinWidth(0), s.Gap(3)).Children(func() {
							ui.Text("PROVENANCE").Style(styleSectionLabel)
							ui.Text(func() string {
								m := a.SelectedMemory.Get()
								if m.SessionTitle != "" {
									return fmt.Sprintf("%s (%s)", m.SessionTitle, m.SessionID)
								}
								return fallbackDash(m.SessionID)
							}).Style(s.FontSize(12.5), s.TextColor(colorText))
							ui.Show(func() bool {
								m := a.SelectedMemory.Get()
								return m.MessageStart != "" || m.MessageEnd != ""
							}, func() {
								ui.Text(func() string {
									m := a.SelectedMemory.Get()
									return fmt.Sprintf("Messages: %s -> %s", fallbackDash(m.MessageStart), fallbackDash(m.MessageEnd))
								}).Style(styleMonoXS)
							})
						})

						ui.Show(func() bool { return a.SelectedMemory.Get().SessionID != "" }, func() {
							ui.Button("Open Source Session ->").
								Label("Open Source Session").
								Style(styleCompactBtn).
								OnClick(func() {
									a.OpenSession(a.SelectedMemory.Peek().SessionID)
								})
						})
					})

					// Sync-ready contract fields card.
					ui.Column().Style(styleCard).Children(func() {
						ui.Text("SYNC-READY RECORD METADATA").Style(styleSectionLabel)

						metaRow("ID", func() string { return fallbackDash(a.SelectedMemory.Get().ID) })
						metaRow("Updated At", func() string { return formatFullTime(a.SelectedMemory.Get().UpdatedAt) })
						metaRow("Deleted At", func() string {
							m := a.SelectedMemory.Get()
							if m.DeletedAt == "" {
								return "Active (not deleted)"
							}
							if m.DeletedReason != "" {
								return fmt.Sprintf("%s — %s", formatFullTime(m.DeletedAt), m.DeletedReason)
							}
							return formatFullTime(m.DeletedAt)
						})
						metaRow("Content Hash", func() string {
							h := a.SelectedMemory.Get().ContentHash
							if len(h) > 16 {
								return h[:16] + "…"
							}
							return fallbackDash(h)
						})
						metaRow("Body Source", func() string {
							return fallbackDash(string(a.SelectedMemory.Get().BodySource))
						})
						metaRow("Local Path", func() string { return fallbackDash(a.SelectedMemory.Get().Path) })
						metaRow("Project", func() string { return fallbackDash(a.SelectedMemory.Get().Project) })
					})

					// Markdown body card.
					ui.Column().Style(styleCard).Children(func() {
						ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
							ui.Text("BODY").Style(styleSectionLabel)
							ui.Text(func() string {
								return "source: " + fallbackDash(string(a.SelectedMemory.Get().BodySource))
							}).Style(styleBadgeNeutral)
						})
						markdown.View(func() string {
							body := a.SelectedMemory.Get().Body
							if strings.TrimSpace(body) == "" {
								return "_No memory body available._"
							}
							return body
						}, &a.mdOpts)
					})
				})
			})
		})
	})
}

func metaRow(key string, value func() string) {
	ui.Row().Style(styleMetaRow).Children(func() {
		ui.Text(key).Style(styleMetaKey)
		ui.Text(value).Style(styleMetaVal)
	})
}

func memoryDisplayTitle(m store.MemoryRecord) string {
	if strings.TrimSpace(m.Summary) != "" {
		return m.Summary
	}
	if strings.TrimSpace(m.Path) != "" {
		return filepath.Base(m.Path)
	}
	return m.ID
}
