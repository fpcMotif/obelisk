// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"context"
	"fmt"
	"strconv"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/obelisk/native/mygo/store"
)

type catalogueFilterKey struct {
	query        string
	source       string
	project      string
	ascending    bool
	includeQuiet bool
}

type detailSelectionKey struct {
	sessionID  string
	subagentID string
}

type memoryFilterKey struct {
	status store.MemoryStatusFilter
	query  string
}

// View builds the root MyGo native interface for Obelisk. It runs once per window.
func (a *App) View() {
	c := ui.Current()

	// 1. Catalogue filter watch: reloads sessions whenever search/filter/sort signals change.
	firstCatalogue := true
	ui.Watch(func() catalogueFilterKey {
		return catalogueFilterKey{
			query:        a.SearchQuery.Get(),
			source:       a.SourceFilter.Get(),
			project:      a.ProjectFilter.Get(),
			ascending:    a.SortAscending.Get(),
			includeQuiet: a.IncludeQuiet.Get(),
		}
	}, func(_, _ catalogueFilterKey) {
		if firstCatalogue {
			firstCatalogue = false
			if a.initialLoaded {
				return
			}
		}
		a.ReloadCatalogue()
	})

	// 2. Detail selection watch: loads session or subagent timeline when selection changes.
	firstDetail := true
	ui.Watch(func() detailSelectionKey {
		return detailSelectionKey{
			sessionID:  a.SelectedSessionID.Get(),
			subagentID: a.ActiveSubagentID.Get(),
		}
	}, func(k, prev detailSelectionKey) {
		if firstDetail {
			firstDetail = false
			if a.initialLoaded {
				return
			}
		}
		if k.sessionID == "" {
			a.clearDetail()
			return
		}
		// Switching to a different parent session exits any active subagent drilldown.
		if prev.sessionID != "" && k.sessionID != prev.sessionID && k.subagentID != "" && k.subagentID == prev.subagentID {
			a.ActiveSubagentID.Set("")
			a.LoadSession(k.sessionID)
			return
		}
		if k.subagentID != "" {
			if a.loadedSessionID == k.sessionID && a.loadedSubagentID == k.subagentID {
				return
			}
			a.LoadSubagent(k.sessionID, k.subagentID)
			return
		}
		if a.loadedSessionID == k.sessionID && a.loadedSubagentID == "" {
			return
		}
		a.LoadSession(k.sessionID)
	})

	// 3. Memories segmented index -> MemoryStatus sync.
	firstMemIdx := true
	ui.Watch(a.memoryStatusIdx.Get, func(idx, _ int) {
		if firstMemIdx {
			firstMemIdx = false
			if a.initialLoaded {
				return
			}
		}
		want := memoryStatusForIndex(idx)
		if a.MemoryStatus.Peek() != want {
			a.MemoryStatus.Set(want)
		}
	})

	// 4. Memories filter watch: keeps segmented index synced and reloads memories.
	firstMemFilter := true
	ui.Watch(func() memoryFilterKey {
		return memoryFilterKey{
			status: a.MemoryStatus.Get(),
			query:  a.MemorySearch.Get(),
		}
	}, func(k, _ memoryFilterKey) {
		if firstMemFilter {
			firstMemFilter = false
			if a.initialLoaded {
				return
			}
		}
		wantIdx := indexForMemoryStatus(k.status)
		if a.memoryStatusIdx.Peek() != wantIdx {
			a.memoryStatusIdx.Set(wantIdx)
		}
		a.ReloadMemories()
	})

	// 5. Selected memory watch: loads full sync-ready record + on-demand file body.
	firstMemSel := true
	ui.Watch(a.SelectedMemoryID.Get, func(id, _ string) {
		if firstMemSel {
			firstMemSel = false
			if a.initialLoaded {
				return
			}
		}
		if id == "" {
			a.SelectedMemory.Set(store.MemoryRecord{})
			return
		}
		if a.SelectedMemory.Peek().ID == id {
			return
		}
		a.LoadMemory(id)
	})

	// Live WAL watcher: zero UI timers; updates arrive exclusively via c.Post on real DB changes.
	if a.watchEnabled {
		if st := a.currentStore(); st != nil {
			watchCtx, cancelWatch := context.WithCancel(context.Background())
			watcher, err := st.Watch(watchCtx, store.WatcherOptions{
				Interval: a.watchInterval,
				Debounce: a.watchDebounce,
			})
			if err == nil {
				go func() {
					for ev := range watcher.Events() {
						event := ev
						c.Post(func() {
							a.HandleWALChange(event)
						})
					}
				}()
				ui.OnCleanup(func() {
					cancelWatch()
					_ = watcher.Close()
				})
			} else {
				cancelWatch()
			}
		}
	}

	ui.OnCleanup(func() {
		a.mu.Lock()
		cancel := a.buildCancel
		a.buildCancel = nil
		a.mu.Unlock()
		if cancel != nil {
			cancel()
		}
	})

	ui.Themed(ObeliskTheme()).Style(styleRoot).Children(func() {
		ui.Split(a.SidebarWidth, a.sidebarView, a.mainWorkspaceView).
			Limits(ui.SplitLimits{FirstMin: 188, FirstMax: 300, SecondMin: 600}).
			Reset(220).
			Style(styleFill)
	})
}

func (a *App) sidebarView() {
	ui.Column().Style(styleSidebarShell).Children(func() {
		// Brand header.
		ui.Column().Style(styleSidebarBrand).Children(func() {
			ui.Row().Style(styleBrandRow).Children(func() {
				ui.Text("◈").Style(styleBrandMark)
				ui.Text("OBELISK").Style(styleBrandTitle)
			})
			ui.Text("Local Memory & Evidence").Style(styleMutedXS)
		})

		// Primary navigation source list.
		ui.Sidebar(a.ActiveTab, func() {
			ui.SidebarSection("Workspace", nil, func() {
				ui.SidebarItem(TabSessions, nil, "Sessions").Children(func() {
					ui.Badge(func() string {
						return strconv.Itoa(a.TotalSessions.Get())
					})
				})
				ui.SidebarItem(TabMemories, nil, "Memories").Children(func() {
					ui.Badge(func() string {
						return strconv.Itoa(a.ActiveMemoriesCount.Get())
					})
				})
				ui.SidebarItem(TabSettings, nil, "Settings")
			})
		}).Label("Workspace navigation").Style(styleSidebarList)

		// Footer status pill and manual refresh trigger.
		ui.Column().Style(styleSidebarFooter).Children(func() {
			ui.Column().Style(styleStatusPill).Children(func() {
				ui.Row().Style(s.Gap(6), s.Align(s.Center)).Children(func() {
					ui.Show(a.DBAvailable, func() {
						ui.Box().Style(styleStatusDotOK)
						ui.Text("read-only WAL").Style(s.FontSize(11.5), s.FontWeight(s.Medium), s.TextColor(colorSuccess))
					}, func() {
						ui.Box().Style(styleStatusDotWarn)
						ui.Text("Database missing").Style(s.FontSize(11.5), s.FontWeight(s.Medium), s.TextColor(colorWarn))
					})
				})
				ui.Text(func() string {
					if !a.DBAvailable.Get() {
						return "Open Settings to build index"
					}
					n := a.LiveRefreshCount.Get()
					if n == 0 {
						if a.WALWatching.Get() {
							return "WAL live · idle"
						}
						return "WAL snapshot ready"
					}
					if n == 1 {
						return "WAL live · 1 refresh"
					}
					return fmt.Sprintf("WAL live · %d refreshes", n)
				}).Style(styleMutedXS)
			})

			ui.Button("Refresh").
				Label("Refresh workspace").
				Style(styleCompactBtn, s.Width(s.Fill)).
				OnClick(func() { a.ReloadAll() })
		})
	})
}

func (a *App) mainWorkspaceView() {
	ui.Column().Style(stylePaneColumn).Children(func() {
		ui.DynamicOn(a.ActiveTab.Get, func(tab string) {
			switch tab {
			case TabMemories:
				a.memoriesWorkspace()
			case TabSettings:
				a.settingsWorkspace()
			default:
				a.sessionsWorkspace()
			}
		})
	})
}
