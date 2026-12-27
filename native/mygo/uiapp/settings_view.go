// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"fmt"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

func (a *App) settingsWorkspace() {
	c := ui.Current()

	ui.ScrollView().Style(styleSettingsScroll).Children(func() {
		ui.Column().Style(styleSettingsInner).Children(func() {
			// Page header.
			ui.Column().Style(s.Gap(4)).Children(func() {
				ui.Text("Settings & Storage").Style(styleTitleLG)
				ui.Text("Read-only SQLite WAL inspection, Spotlight protection, and explicit index controls.").Style(styleMutedSM)
			})

			// Last action feedback banner.
			ui.Show(func() bool { return a.StatusMessage.Get() != "" }, func() {
				ui.Row().Style(styleStatusBanner, s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
					ui.Text(a.StatusMessage).Style(s.FontSize(12), s.TextColor(colorLavender), s.Grow(1))
					ui.Button("Dismiss").Style(styleCompactBtn).OnClick(func() {
						a.StatusMessage.Set("")
					})
				})
			})

			// Explicit local actions panel (immediately reachable without scrolling).
			ui.Column().Style(styleCard).Children(func() {
				ui.Text("ACTIONS").Style(styleSectionLabel)
				ui.Text("All indexing writes remain owned by the Obelisk CLI / daemon. This native client stays strictly read-only.").
					Style(styleMutedSM)

				ui.Row().Style(styleActionRow).Children(func() {
					ui.Button("Reveal Database Path").
						Label("Reveal Database Path").
						OnClick(func() {
							a.RevealDatabase()
						})

					ui.PrimaryButton(func() string {
						if a.BuildRunning.Get() {
							return "Running obelisk --build…"
						}
						return "Run obelisk --build"
					}).
						Label("Run obelisk --build").
						Disabled(a.BuildRunning).
						OnClick(func() {
							a.RunBuild(c)
						})

					ui.Button("Reload Diagnostics").
						Label("Reload Diagnostics").
						OnClick(func() {
							a.ReloadSettings()
						})
				})

				ui.Show(func() bool {
					return a.BuildStatus.Get() != "" || a.BuildOutput.Get() != ""
				}, func() {
					ui.Column().Style(s.Gap(6), s.Margin(4, 0, 0, 0)).Children(func() {
						ui.Show(func() bool { return a.BuildStatus.Get() != "" }, func() {
							ui.Text(a.BuildStatus).Style(s.FontSize(12), s.FontWeight(s.Medium), s.TextColor(colorLavender))
						})
						ui.Show(func() bool { return a.BuildOutput.Get() != "" }, func() {
							ui.Column().Style(styleCodeBlock).Children(func() {
								ui.Text(a.BuildOutput).Style(styleMonoSM)
							})
						})
					})
				})
			})

			// Spotlight / APFS exclusion panel.
			ui.Column().Style(styleCard).Children(func() {
				ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
					ui.Text("SPOTLIGHT & APFS EXCLUSION").Style(styleSectionLabel)
					ui.Show(func() bool { return a.Settings.Get().MetadataNeverIndexPresent }, func() {
						ui.Text("Protected").Style(styleBadgeSuccess)
					}, func() {
						ui.Text("Missing").Style(styleBadgeWarn)
					})
				})

				ui.Text("Keeping .metadata_never_index inside the Obelisk data directory prevents macOS Spotlight from indexing private local transcripts and memories.").
					Style(styleMutedSM)

				metaRow("Marker File", func() string { return fallbackDash(a.Settings.Get().Paths.MetadataNeverIndexPath) })

				ui.Row().Style(styleActionRow).Children(func() {
					ui.Button(func() string {
						if a.Settings.Get().MetadataNeverIndexPresent {
							return "Remove .metadata_never_index"
						}
						return "Create .metadata_never_index"
					}).
						Label("Toggle metadata never index").
						OnClick(func() {
							a.ToggleNeverIndex()
						})
				})
			})

			// Database & Runtime diagnostics panel.
			ui.Column().Style(styleCard).Children(func() {
				ui.Row().Style(s.Justify(s.SpaceBetween), s.Align(s.Center)).Children(func() {
					ui.Text("DATABASE & RUNTIME").Style(styleSectionLabel)
					ui.Text("read-only WAL").Style(styleBadgeSuccess)
				})

				metaRow("Database Path", func() string { return fallbackDash(a.Settings.Get().Paths.DBPath) })
				metaRow("Storage Layout", func() string { return fallbackDash(string(a.Settings.Get().Paths.Layout)) })
				metaRow("Data Directory", func() string { return fallbackDash(a.Settings.Get().Paths.DataDir) })
				metaRow("Config Directory", func() string { return fallbackDash(a.Settings.Get().Paths.ConfigDir) })
				metaRow("Database Size", func() string {
					st := a.Settings.Get()
					if !st.DBExists {
						return "Not found"
					}
					return formatBytes(st.DBSizeBytes)
				})
				metaRow("WAL File Size", func() string {
					st := a.Settings.Get()
					if !st.WALExists {
						return "No active -wal file"
					}
					return formatBytes(st.WALSizeBytes)
				})
				metaRow("SQLite Driver", func() string {
					st := a.Settings.Get()
					if st.DriverName == "" {
						return "—"
					}
					return fmt.Sprintf("%s %s", st.DriverName, st.DriverVersion)
				})
				metaRow("SQLite Version", func() string { return fallbackDash(a.Settings.Get().SQLiteVersion) })
				metaRow("Journal Mode", func() string { return fallbackDash(a.Settings.Get().JournalMode) })
				metaRow("Daemon Heartbeat", func() string {
					dm := a.Daemon.Get()
					st := a.Settings.Get()
					lockState := "writer lock idle"
					if st.WriterLockExists {
						lockState = "writer.lock.sqlite present"
					}
					if !dm.HasHeartbeat {
						return "No heartbeat recorded (" + lockState + ")"
					}
					return fmt.Sprintf("%s (%s)", formatEpochMs(dm.AppHeartbeatMs), lockState)
				})
				metaRow("Last Index Build", func() string {
					dm := a.Daemon.Get()
					if !dm.HasLastBuild {
						return "No build marker recorded"
					}
					return formatEpochMs(dm.LastBuildMs)
				})
				metaRow("Index Summary", func() string {
					stats := a.Stats.Get()
					return fmt.Sprintf(
						"%d sessions (%d quiet) · %d visible messages · %d active / %d archived memories",
						stats.Sessions, stats.QuietSessions, stats.VisibleMessages,
						stats.MemoriesActive, stats.MemoriesArchived,
					)
				})
			})
		})
	})
}
