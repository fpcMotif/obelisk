// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package uiapp

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/markdown"
	"github.com/fpcMotif/obelisk/native/mygo/store"
)

// Workspace tab identifiers bound to ui.Sidebar and App.ActiveTab.
const (
	TabSessions = "sessions"
	TabMemories = "memories"
	TabSettings = "settings"

	defaultCatalogueLimit = 250
	defaultMemoriesLimit  = 250
	defaultBuildTimeout   = 5 * time.Minute
)

// DaemonMarkers holds read-only daemon heartbeat and last-build markers from index_state.
type DaemonMarkers struct {
	HasHeartbeat   bool
	AppHeartbeatMs int64
	HasLastBuild   bool
	LastBuildMs    int64
}

// Options configures NewApp. All side-effect hooks default to package store helpers
// and can be replaced in headless unit tests.
type Options struct {
	Store         *store.Store
	ResolvedPaths store.ObeliskPaths
	DBMissingErr  string

	// WatchEnabled enables live WAL change watching via store.Watch inside App.View.
	WatchEnabled  bool
	WatchInterval time.Duration
	WatchDebounce time.Duration

	// ObeliskHome and BuildBinary are forwarded to TriggerBuild.
	ObeliskHome string
	BuildBinary string

	// Injectable action hooks (defaulting to store.* when nil).
	RevealPath       func(path string) error
	TriggerBuild     func(ctx context.Context, opts store.BuildOptions) (store.BuildResult, error)
	EnsureNeverIndex func(dataDir string) (bool, error)
	RemoveNeverIndex func(dataDir string) error
}

// App owns the reactive state, read-only store handle, and action methods for Obelisk's native GUI.
type App struct {
	mu           sync.Mutex
	store        *store.Store
	ownedStore   bool
	paths        store.ObeliskPaths
	dbMissingErr string

	watchEnabled  bool
	watchInterval time.Duration
	watchDebounce time.Duration

	obeliskHome string
	buildBinary string

	revealPath       func(path string) error
	triggerBuild     func(ctx context.Context, opts store.BuildOptions) (store.BuildResult, error)
	ensureNeverIndex func(dataDir string) (bool, error)
	removeNeverIndex func(dataDir string) error

	// Navigation & split pane geometry.
	ActiveTab          *ui.Signal[string]
	SidebarWidth       *ui.Signal[float32]
	SessionsSplitWidth *ui.Signal[float32]
	MemoriesSplitWidth *ui.Signal[float32]

	// Sessions catalogue & filters.
	SearchQuery       *ui.Signal[string]
	SourceFilter      *ui.Signal[string]
	ProjectFilter     *ui.Signal[string]
	SortAscending     *ui.Signal[bool]
	IncludeQuiet      *ui.Signal[bool]
	Sessions          *ui.Signal[[]store.SessionSummary]
	TotalSessions     *ui.Signal[int]
	SourceOptions     *ui.Signal[[]string]
	ProjectOptions    *ui.Signal[[]string]
	SelectedSessionID *ui.Signal[string]

	// Session detail & subagent drilldown.
	ActiveSubagentID   *ui.Signal[string]
	ActiveSubagentMeta *ui.Signal[store.SubagentRef]
	ShowThinking       *ui.Signal[bool]
	DetailSnapshot     *ui.Signal[store.SessionDetailSnapshot]
	DetailMessages     *ui.Signal[[]store.AssembledMessage]
	DetailError        *ui.Signal[string]

	// Memories workspace.
	MemoryStatus          *ui.Signal[store.MemoryStatusFilter]
	memoryStatusIdx       *ui.Signal[int]
	MemorySearch          *ui.Signal[string]
	Memories              *ui.Signal[[]store.MemoryRecord]
	SelectedMemoryID      *ui.Signal[string]
	SelectedMemory        *ui.Signal[store.MemoryRecord]
	ActiveMemoriesCount   *ui.Signal[int]
	ArchivedMemoriesCount *ui.Signal[int]

	// Settings, live WAL & build status.
	Settings         *ui.Signal[store.SettingsStatus]
	Stats            *ui.Signal[store.StoreStats]
	Daemon           *ui.Signal[DaemonMarkers]
	LiveRefreshCount *ui.Signal[int]
	LastWALReason    *ui.Signal[string]
	WALWatching      *ui.Signal[bool]
	BuildRunning     *ui.Signal[bool]
	BuildStatus      *ui.Signal[string]
	BuildOutput      *ui.Signal[string]
	StatusMessage    *ui.Signal[string]
	DBAvailable      *ui.Signal[bool]
	DBMissingReason  *ui.Signal[string]

	// Main-thread tracking fields & shared markdown options.
	initialLoaded    bool
	loadedSessionID  string
	loadedSubagentID string
	mdOpts           markdown.Options
	buildCancel      context.CancelFunc
}

// NewApp creates an App model and synchronously loads the initial workspace snapshot
// when a Store is available so the first frame renders immediately with real data.
func NewApp(opts Options) *App {
	paths := opts.ResolvedPaths
	if opts.Store != nil {
		paths = opts.Store.Paths()
	}

	revealFn := opts.RevealPath
	if revealFn == nil {
		revealFn = store.RevealPath
	}
	buildFn := opts.TriggerBuild
	if buildFn == nil {
		buildFn = store.TriggerBuild
	}
	ensureNeverIdxFn := opts.EnsureNeverIndex
	if ensureNeverIdxFn == nil {
		ensureNeverIdxFn = store.EnsureMetadataNeverIndex
	}
	removeNeverIdxFn := opts.RemoveNeverIndex
	if removeNeverIdxFn == nil {
		removeNeverIdxFn = store.RemoveMetadataNeverIndex
	}

	a := &App{
		store:            opts.Store,
		paths:            paths,
		dbMissingErr:     opts.DBMissingErr,
		watchEnabled:     opts.WatchEnabled,
		watchInterval:    opts.WatchInterval,
		watchDebounce:    opts.WatchDebounce,
		obeliskHome:      opts.ObeliskHome,
		buildBinary:      opts.BuildBinary,
		revealPath:       revealFn,
		triggerBuild:     buildFn,
		ensureNeverIndex: ensureNeverIdxFn,
		removeNeverIndex: removeNeverIdxFn,

		ActiveTab:          ui.NewSignal(TabSessions),
		SidebarWidth:       ui.NewSignal[float32](220),
		SessionsSplitWidth: ui.NewSignal[float32](492),
		MemoriesSplitWidth: ui.NewSignal[float32](410),

		SearchQuery:       ui.NewSignal(""),
		SourceFilter:      ui.NewSignal("all"),
		ProjectFilter:     ui.NewSignal("all"),
		SortAscending:     ui.NewSignal(false),
		IncludeQuiet:      ui.NewSignal(false),
		Sessions:          ui.NewSignalFunc([]store.SessionSummary(nil), slices.Equal),
		TotalSessions:     ui.NewSignal(0),
		SourceOptions:     ui.NewSignalFunc([]string{"all"}, slices.Equal),
		ProjectOptions:    ui.NewSignalFunc([]string{"all"}, slices.Equal),
		SelectedSessionID: ui.NewSignal(""),

		ActiveSubagentID:   ui.NewSignal(""),
		ActiveSubagentMeta: ui.NewSignal(store.SubagentRef{}),
		ShowThinking:       ui.NewSignal(false),
		DetailSnapshot:     ui.NewSignalFunc(store.SessionDetailSnapshot{}, nil),
		DetailMessages:     ui.NewSignalFunc([]store.AssembledMessage(nil), nil),
		DetailError:        ui.NewSignal(""),

		MemoryStatus:          ui.NewSignal(store.MemoryStatusActive),
		memoryStatusIdx:       ui.NewSignal(0),
		MemorySearch:          ui.NewSignal(""),
		Memories:              ui.NewSignalFunc([]store.MemoryRecord(nil), slices.Equal),
		SelectedMemoryID:      ui.NewSignal(""),
		SelectedMemory:        ui.NewSignal(store.MemoryRecord{}),
		ActiveMemoriesCount:   ui.NewSignal(0),
		ArchivedMemoriesCount: ui.NewSignal(0),

		Settings:         ui.NewSignal(store.SettingsStatus{Paths: paths, ReadOnly: true}),
		Stats:            ui.NewSignalFunc(store.StoreStats{}, nil),
		Daemon:           ui.NewSignal(DaemonMarkers{}),
		LiveRefreshCount: ui.NewSignal(0),
		LastWALReason:    ui.NewSignal(""),
		WALWatching:      ui.NewSignal(opts.WatchEnabled && opts.Store != nil),
		BuildRunning:     ui.NewSignal(false),
		BuildStatus:      ui.NewSignal(""),
		BuildOutput:      ui.NewSignal(""),
		StatusMessage:    ui.NewSignal(""),
		DBAvailable:      ui.NewSignal(opts.Store != nil),
		DBMissingReason:  ui.NewSignal(opts.DBMissingErr),

		mdOpts: obeliskMarkdownOptions(),
	}

	a.ReloadAll()
	a.initialLoaded = true
	return a
}

// Close cancels any in-flight background build and closes any store owned by App.
func (a *App) Close() {
	a.mu.Lock()
	cancel := a.buildCancel
	a.buildCancel = nil
	var owned *store.Store
	if a.ownedStore && a.store != nil {
		owned = a.store
		a.store = nil
		a.ownedStore = false
	}
	a.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if owned != nil {
		_ = owned.Close()
	}
}

func (a *App) currentStore() *store.Store {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.store
}

// ReloadAll synchronously refreshes settings, stats, catalogue, active session/subagent, and memories.
func (a *App) ReloadAll() {
	a.ReloadSettings()
	a.ReloadCatalogue()
	a.ReloadMemories()

	if a.currentStore() == nil {
		a.clearDetail()
		return
	}

	sid := a.SelectedSessionID.Peek()
	aid := a.ActiveSubagentID.Peek()
	if sid == "" {
		a.clearDetail()
		return
	}
	if aid != "" {
		a.LoadSubagent(sid, aid)
	} else {
		a.LoadSession(sid)
	}
}

// ReloadCatalogue refreshes source/project filter options and the filtered session catalogue.
func (a *App) ReloadCatalogue() {
	st := a.currentStore()
	if st == nil {
		a.Sessions.Set(nil)
		a.TotalSessions.Set(0)
		a.SourceOptions.Set([]string{"all"})
		a.ProjectOptions.Set([]string{"all"})
		return
	}

	ctx := context.Background()

	// Refresh available sources.
	if sources, err := st.ListSources(ctx); err == nil {
		opts := make([]string, 0, len(sources)+1)
		opts = append(opts, "all")
		for _, src := range sources {
			if src.Source != "" {
				opts = append(opts, src.Source)
			}
		}
		a.SourceOptions.Set(opts)
	}

	srcFilter := a.SourceFilter.Peek()

	// Refresh projects scoped to current source filter.
	if projects, err := st.ListProjects(ctx, srcFilter); err == nil {
		opts := make([]string, 0, len(projects)+1)
		opts = append(opts, "all")
		for _, p := range projects {
			if p.Project != "" {
				opts = append(opts, p.Project)
			}
		}
		a.ProjectOptions.Set(opts)

		curProj := a.ProjectFilter.Peek()
		if curProj != "" && curProj != "all" && !slices.Contains(opts, curProj) {
			a.ProjectFilter.Set("all")
		}
	}

	res, err := st.ListSessions(ctx, store.SessionCatalogueFilter{
		Source:       srcFilter,
		Project:      a.ProjectFilter.Peek(),
		Query:        a.SearchQuery.Peek(),
		IncludeQuiet: a.IncludeQuiet.Peek(),
		Ascending:    a.SortAscending.Peek(),
		Limit:        defaultCatalogueLimit,
	})
	if err != nil {
		a.StatusMessage.Set("Failed to list sessions: " + err.Error())
		return
	}

	rows := slices.Clone(res.Sessions)
	a.Sessions.Set(rows)
	a.TotalSessions.Set(res.Total)

	curID := a.SelectedSessionID.Peek()
	if len(rows) == 0 {
		if curID != "" {
			a.ActiveSubagentID.Set("")
			a.SelectedSessionID.Set("")
		}
		return
	}

	found := false
	for _, r := range rows {
		if r.ID == curID {
			found = true
			break
		}
	}
	if !found {
		a.ActiveSubagentID.Set("")
		a.SelectedSessionID.Set(rows[0].ID)
	}
}

// LoadSession loads an ADR 0007 main-timeline session snapshot.
func (a *App) LoadSession(sessionID string) {
	st := a.currentStore()
	if st == nil || strings.TrimSpace(sessionID) == "" {
		a.clearDetail()
		return
	}

	snap, err := st.GetSessionDetail(context.Background(), sessionID)
	if err != nil {
		a.DetailError.Set("Failed to load session: " + err.Error())
		a.DetailSnapshot.Set(store.SessionDetailSnapshot{})
		a.DetailMessages.Set(nil)
		a.loadedSessionID = ""
		a.loadedSubagentID = ""
		return
	}

	a.loadedSessionID = sessionID
	a.loadedSubagentID = ""
	a.DetailError.Set("")
	a.ActiveSubagentMeta.Set(store.SubagentRef{})
	if a.ActiveSubagentID.Peek() != "" {
		a.ActiveSubagentID.Set("")
	}
	a.DetailSnapshot.Set(snap)
	a.DetailMessages.Set(slices.Clone(snap.Messages))
}

// LoadSubagent drills down into a subagent's ADR 0007 timeline snapshot.
func (a *App) LoadSubagent(sessionID, agentID string) {
	st := a.currentStore()
	if st == nil || strings.TrimSpace(agentID) == "" {
		return
	}

	// Capture rich subagent metadata from current snapshot or store before replacing DetailSnapshot.
	meta := store.SubagentRef{AgentID: agentID, SessionID: sessionID}
	prevSnap := a.DetailSnapshot.Peek()
	matchedMeta := false
	for _, sa := range prevSnap.Subagents {
		if sa.AgentID == agentID {
			meta = sa
			matchedMeta = true
			break
		}
	}
	if !matchedMeta && sessionID != "" {
		if list, err := st.ListSubagents(context.Background(), sessionID); err == nil {
			for _, sa := range list {
				if sa.AgentID == agentID {
					meta = sa
					break
				}
			}
		}
	}

	snap, err := st.GetSubagentDetail(context.Background(), sessionID, agentID)
	if err != nil {
		a.DetailError.Set("Failed to load subagent: " + err.Error())
		return
	}

	effectiveSessionID := sessionID
	if effectiveSessionID == "" && snap.Session != nil {
		effectiveSessionID = snap.Session.ID
	}
	if meta.SessionID == "" {
		meta.SessionID = effectiveSessionID
	}

	a.loadedSessionID = effectiveSessionID
	a.loadedSubagentID = agentID
	a.DetailError.Set("")
	a.ActiveSubagentMeta.Set(meta)
	if effectiveSessionID != "" && a.SelectedSessionID.Peek() != effectiveSessionID {
		a.SelectedSessionID.Set(effectiveSessionID)
	}
	if a.ActiveSubagentID.Peek() != agentID {
		a.ActiveSubagentID.Set(agentID)
	}
	a.DetailSnapshot.Set(snap)
	a.DetailMessages.Set(slices.Clone(snap.Messages))
}

// ExitSubagent returns from a subagent drilldown to the parent session timeline.
func (a *App) ExitSubagent() {
	sid := a.SelectedSessionID.Peek()
	if sid == "" {
		if meta := a.ActiveSubagentMeta.Peek(); meta.SessionID != "" {
			sid = meta.SessionID
		}
	}
	a.ActiveSubagentID.Set("")
	a.ActiveSubagentMeta.Set(store.SubagentRef{})
	if sid != "" {
		a.LoadSession(sid)
	}
}

// OpenSession navigates directly to a target session (e.g. from Memory provenance).
func (a *App) OpenSession(sessionID string) {
	if strings.TrimSpace(sessionID) == "" {
		return
	}
	a.ActiveTab.Set(TabSessions)
	a.ActiveSubagentID.Set("")
	a.ActiveSubagentMeta.Set(store.SubagentRef{})

	// Ensure the target session is visible in the catalogue if filters currently hide it.
	inList := false
	for _, s := range a.Sessions.Peek() {
		if s.ID == sessionID {
			inList = true
			break
		}
	}
	if !inList {
		a.SearchQuery.Set("")
		a.SourceFilter.Set("all")
		a.ProjectFilter.Set("all")
	}

	a.SelectedSessionID.Set(sessionID)
	a.LoadSession(sessionID)
}

// ReloadMemories refreshes the memories list using MemoryStatus and MemorySearch.
func (a *App) ReloadMemories() {
	st := a.currentStore()
	if st == nil {
		a.Memories.Set(nil)
		a.SelectedMemoryID.Set("")
		a.SelectedMemory.Set(store.MemoryRecord{})
		return
	}

	records, err := st.ListMemories(context.Background(), store.MemoryFilter{
		Status:       a.MemoryStatus.Peek(),
		Query:        a.MemorySearch.Peek(),
		SkipFileBody: true,
		Limit:        defaultMemoriesLimit,
	})
	if err != nil {
		a.StatusMessage.Set("Failed to list memories: " + err.Error())
		return
	}

	rows := slices.Clone(records)
	a.Memories.Set(rows)

	if len(rows) == 0 {
		a.SelectedMemoryID.Set("")
		a.SelectedMemory.Set(store.MemoryRecord{})
		return
	}

	curID := a.SelectedMemoryID.Peek()
	found := false
	for _, m := range rows {
		if m.ID == curID {
			found = true
			break
		}
	}
	if !found {
		curID = rows[0].ID
		a.SelectedMemoryID.Set(curID)
	}
	a.LoadMemory(curID)
}

// LoadMemory fetches the full sync-ready MemoryRecord (including on-demand file body) for id.
func (a *App) LoadMemory(id string) {
	st := a.currentStore()
	if st == nil || strings.TrimSpace(id) == "" {
		a.SelectedMemory.Set(store.MemoryRecord{})
		return
	}

	rec, err := st.GetMemory(context.Background(), id)
	if err != nil {
		a.SelectedMemory.Set(store.MemoryRecord{})
		return
	}
	a.SelectedMemory.Set(rec)
}

// ReloadSettings refreshes SettingsStatus, StoreStats, memory counts, and read-only daemon markers.
func (a *App) ReloadSettings() {
	st := a.currentStore()
	if st == nil {
		status := a.offlineSettingsStatus()
		a.Settings.Set(status)
		a.Stats.Set(store.StoreStats{})
		a.ActiveMemoriesCount.Set(0)
		a.ArchivedMemoriesCount.Set(0)
		a.Daemon.Set(DaemonMarkers{})
		a.DBAvailable.Set(false)
		return
	}

	ctx := context.Background()
	status := st.SettingsStatus(ctx)
	a.Settings.Set(status)
	a.DBAvailable.Set(true)
	a.DBMissingReason.Set("")

	if stats, err := st.GetStats(ctx, ""); err == nil {
		a.Stats.Set(stats)
		a.ActiveMemoriesCount.Set(stats.MemoriesActive)
		a.ArchivedMemoriesCount.Set(stats.MemoriesArchived)
	}

	a.Daemon.Set(readDaemonMarkers(ctx, st.DB()))
}

// HandleWALChange handles a live WAL/DB change event on the UI main thread,
// refreshing visible views cleanly without discarding filter or navigation state.
func (a *App) HandleWALChange(ev store.ChangeEvent) {
	a.LiveRefreshCount.Set(a.LiveRefreshCount.Peek() + 1)
	if ev.Reason != "" {
		a.LastWALReason.Set(ev.Reason)
	} else {
		a.LastWALReason.Set("wal_changed")
	}

	a.ReloadSettings()
	a.ReloadCatalogue()
	a.ReloadMemories()

	sid := a.SelectedSessionID.Peek()
	aid := a.ActiveSubagentID.Peek()
	if sid != "" {
		if aid != "" {
			a.LoadSubagent(sid, aid)
		} else {
			a.LoadSession(sid)
		}
	}
}

// ToggleNeverIndex creates or removes `<dataDir>/.metadata_never_index` and refreshes Settings.
func (a *App) ToggleNeverIndex() {
	cur := a.Settings.Peek()
	dataDir := cur.Paths.DataDir
	if dataDir == "" {
		dataDir = a.paths.DataDir
	}
	if dataDir == "" {
		a.StatusMessage.Set("Cannot toggle .metadata_never_index: data directory is unknown.")
		return
	}

	if cur.MetadataNeverIndexPresent {
		if err := a.removeNeverIndex(dataDir); err != nil {
			a.StatusMessage.Set("Failed to remove .metadata_never_index: " + err.Error())
			return
		}
		a.StatusMessage.Set("Removed .metadata_never_index from " + dataDir)
	} else {
		created, err := a.ensureNeverIndex(dataDir)
		if err != nil {
			a.StatusMessage.Set("Failed to create .metadata_never_index: " + err.Error())
			return
		}
		if created {
			a.StatusMessage.Set("Created .metadata_never_index in " + dataDir)
		} else {
			a.StatusMessage.Set(".metadata_never_index already present in " + dataDir)
		}
	}
	a.ReloadSettings()
}

// RevealDatabase reveals the database file (or data directory if DB is missing) via RevealPath.
func (a *App) RevealDatabase() {
	cur := a.Settings.Peek()
	target := cur.Paths.DBPath
	if target == "" {
		target = a.paths.DBPath
	}
	if !cur.DBExists && cur.Paths.DataDir != "" {
		if _, err := os.Stat(target); errors.Is(err, os.ErrNotExist) {
			target = cur.Paths.DataDir
		}
	}
	if target == "" {
		a.StatusMessage.Set("Database path is not resolved.")
		return
	}
	if err := a.revealPath(target); err != nil {
		a.StatusMessage.Set("Reveal failed: " + err.Error())
		return
	}
	a.StatusMessage.Set("Revealed " + target)
}

// RunBuild executes `obelisk --build` off the main thread and posts the result back via c.Post.
func (a *App) RunBuild(c *ui.Context) {
	if a.BuildRunning.Peek() {
		return
	}
	a.BuildRunning.Set(true)
	a.BuildStatus.Set("Running obelisk --build…")
	a.BuildOutput.Set("")

	ctx, cancel := context.WithTimeout(context.Background(), defaultBuildTimeout)
	a.mu.Lock()
	if a.buildCancel != nil {
		a.buildCancel()
	}
	a.buildCancel = cancel
	obeliskHome := a.obeliskHome
	binary := a.buildBinary
	buildFn := a.triggerBuild
	a.mu.Unlock()

	go func() {
		defer cancel()
		res, err := buildFn(ctx, store.BuildOptions{
			Binary:      binary,
			ObeliskHome: obeliskHome,
		})

		c.Post(func() {
			a.mu.Lock()
			a.buildCancel = nil
			a.mu.Unlock()

			a.BuildRunning.Set(false)
			var combined strings.Builder
			if out := strings.TrimSpace(res.Stdout); out != "" {
				combined.WriteString(out)
			}
			if errOut := strings.TrimSpace(res.Stderr); errOut != "" {
				if combined.Len() > 0 {
					combined.WriteString("\n")
				}
				combined.WriteString(errOut)
			}
			a.BuildOutput.Set(combined.String())

			if err != nil {
				a.BuildStatus.Set(fmt.Sprintf("Build failed (exit %d): %v", res.ExitCode, err))
				a.StatusMessage.Set("obelisk --build failed.")
				return
			}

			a.BuildStatus.Set(fmt.Sprintf("Build succeeded (exit %d, %s)", res.ExitCode, res.Duration.Round(time.Millisecond)))
			a.StatusMessage.Set("Index build finished.")

			// If launched without an existing DB, attempt to open the newly built DB now.
			if a.currentStore() == nil && a.paths.DBPath != "" {
				if opened, openErr := store.Open(context.Background(), store.OpenOptions{DBPath: a.paths.DBPath}); openErr == nil {
					a.mu.Lock()
					a.store = opened
					a.ownedStore = true
					a.mu.Unlock()
				}
			}
			a.ReloadAll()
		})
	}()
}

func (a *App) clearDetail() {
	a.loadedSessionID = ""
	a.loadedSubagentID = ""
	a.DetailError.Set("")
	a.ActiveSubagentMeta.Set(store.SubagentRef{})
	a.DetailSnapshot.Set(store.SessionDetailSnapshot{})
	a.DetailMessages.Set(nil)
}

func (a *App) offlineSettingsStatus() store.SettingsStatus {
	status := store.SettingsStatus{
		Paths:         a.paths,
		DriverName:    store.DriverName,
		DriverVersion: store.DriverVersion,
		ReadOnly:      true,
	}
	if a.paths.DBPath != "" {
		if fi, err := os.Stat(a.paths.DBPath); err == nil {
			status.DBExists = true
			status.DBSizeBytes = fi.Size()
		}
		if fi, err := os.Stat(a.paths.DBPath + "-wal"); err == nil {
			status.WALExists = true
			status.WALSizeBytes = fi.Size()
		}
		if _, err := os.Stat(a.paths.DBPath + "-shm"); err == nil {
			status.SHMExists = true
		}
	}
	if a.paths.WriterLockPath != "" {
		if _, err := os.Stat(a.paths.WriterLockPath); err == nil {
			status.WriterLockExists = true
		}
	}
	neverIdx := a.paths.MetadataNeverIndexPath
	if neverIdx == "" && a.paths.DataDir != "" {
		neverIdx = filepath.Join(a.paths.DataDir, ".metadata_never_index")
	}
	if neverIdx != "" {
		if _, err := os.Stat(neverIdx); err == nil {
			status.MetadataNeverIndexPresent = true
		}
	}
	return status
}

func readDaemonMarkers(ctx context.Context, db *sql.DB) DaemonMarkers {
	if db == nil {
		return DaemonMarkers{}
	}
	rows, err := db.QueryContext(ctx, `
		SELECT jsonl_path, COALESCE(mtime, 0)
		FROM index_state
		WHERE jsonl_path IN ('__app_heartbeat__', '__last_build__')`)
	if err != nil {
		return DaemonMarkers{}
	}
	defer rows.Close()

	var m DaemonMarkers
	for rows.Next() {
		var key string
		var mtime float64
		if scanErr := rows.Scan(&key, &mtime); scanErr != nil {
			continue
		}
		ms := int64(mtime)
		switch key {
		case "__app_heartbeat__":
			m.HasHeartbeat = true
			m.AppHeartbeatMs = ms
		case "__last_build__":
			m.HasLastBuild = true
			m.LastBuildMs = ms
		}
	}
	return m
}

func memoryStatusForIndex(idx int) store.MemoryStatusFilter {
	switch idx {
	case 1:
		return store.MemoryStatusArchived
	case 2:
		return store.MemoryStatusAll
	default:
		return store.MemoryStatusActive
	}
}

func indexForMemoryStatus(status store.MemoryStatusFilter) int {
	switch status {
	case store.MemoryStatusArchived:
		return 1
	case store.MemoryStatusAll:
		return 2
	default:
		return 0
	}
}

func formatShortTime(ts string) string {
	trimmed := strings.TrimSpace(ts)
	if trimmed == "" {
		return "—"
	}
	for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02T15:04:05"} {
		if parsed, err := time.Parse(layout, trimmed); err == nil {
			return parsed.UTC().Format("Jan 02 15:04")
		}
	}
	if len(trimmed) >= 16 {
		return strings.Replace(trimmed[:16], "T", " ", 1)
	}
	return trimmed
}

func formatFullTime(ts string) string {
	trimmed := strings.TrimSpace(ts)
	if trimmed == "" {
		return "—"
	}
	for _, layout := range []string{time.RFC3339Nano, time.RFC3339} {
		if parsed, err := time.Parse(layout, trimmed); err == nil {
			return parsed.UTC().Format("2006-01-02 15:04:05 UTC")
		}
	}
	return trimmed
}

func formatEpochMs(ms int64) string {
	if ms <= 0 {
		return "—"
	}
	return time.UnixMilli(ms).UTC().Format("2006-01-02 15:04:05 UTC")
}

func formatBytes(n int64) string {
	if n < 0 {
		return "0 B"
	}
	const unit = 1024
	if n < unit {
		return fmt.Sprintf("%d B", n)
	}
	div, exp := int64(unit), 0
	for v := n / unit; v >= unit; v /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %ciB", float64(n)/float64(div), "KMGTPE"[exp])
}

func formatDurationMs(ms *int64) string {
	if ms == nil || *ms <= 0 {
		return ""
	}
	if *ms < 1000 {
		return fmt.Sprintf("%dms", *ms)
	}
	return fmt.Sprintf("%.2fs", float64(*ms)/1000.0)
}

func fallbackDash(v string) string {
	if strings.TrimSpace(v) == "" {
		return "—"
	}
	return v
}
