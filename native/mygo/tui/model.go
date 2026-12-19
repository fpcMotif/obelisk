// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package tui

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"time"

	"charm.land/bubbles/v2/textinput"
	"charm.land/bubbles/v2/viewport"
	tea "charm.land/bubbletea/v2"

	"github.com/fpcMotif/obelisk/native/mygo/store"
)

const (
	// WideLayoutMinWidth is the terminal width threshold for side-by-side master-detail panes.
	WideLayoutMinWidth = 104

	defaultTermWidth  = 120
	defaultTermHeight = 36
	minTermWidth      = 40
	minTermHeight     = 14

	defaultCatalogueLimit = 250
	defaultMemoryLimit    = 250
	daemonHeartbeatMaxMs  = 60_000
)

// Tab identifies the active top-level workspace.
type Tab int

const (
	TabSessions Tab = iota
	TabMemories
	TabSettings
)

// String returns a human-readable tab label.
func (t Tab) String() string {
	switch t {
	case TabSessions:
		return "Sessions"
	case TabMemories:
		return "Memories"
	case TabSettings:
		return "Settings"
	default:
		return "Unknown"
	}
}

// Pane identifies which half of a master-detail workspace currently holds keyboard focus.
type Pane int

const (
	PaneList Pane = iota
	PaneDetail
)

// toastKind classifies transient status messages in the footer bar.
type toastKind int

const (
	toastInfo toastKind = iota
	toastOK
	toastErr
)

// WALChangedMsg is emitted whenever the live store.Watcher detects a database or WAL update.
type WALChangedMsg struct {
	Event store.ChangeEvent
}

// BuildFinishedMsg is emitted when an asynchronous `obelisk --build` invocation completes.
type BuildFinishedMsg struct {
	Result store.BuildResult
	Err    error
}

// RevealFinishedMsg is emitted when RevealPath finishes executing.
type RevealFinishedMsg struct {
	Path string
	Err  error
}

// indexMarkers captures read-only heartbeat and last-build markers from index_state.
type indexMarkers struct {
	HasHeartbeat bool
	HeartbeatMs  int64
	HasLastBuild bool
	LastBuildMs  int64
}

// Options configures the Obelisk Bubble Tea v2 Model.
type Options struct {
	// Store is an open read-only Obelisk store. May be nil to launch in calm
	// missing-DB onboarding/settings mode.
	Store *store.Store
	// Paths provides resolved Obelisk paths when Store is nil.
	Paths store.ObeliskPaths
	// MissingDBErr carries the reason Store could not be opened when Store is nil.
	MissingDBErr error
	// OpenStore optionally re-opens the store after `obelisk --build` creates the DB.
	OpenStore func(ctx context.Context) (*store.Store, error)
	// WatchInterval overrides store.WatcherOptions.Interval (default 750ms).
	WatchInterval time.Duration
	// WatchDebounce overrides store.WatcherOptions.Debounce (default 150ms).
	WatchDebounce time.Duration
	// DisableWatch disables automatic WAL polling (useful in deterministic unit tests).
	DisableWatch bool
	// Version is displayed in the Settings view and help modal.
	Version string
	// Now overrides time.Now for deterministic relative timestamps in tests.
	Now func() time.Time

	// Injectable action hooks (defaulting to store.* helpers).
	RevealPath       func(path string) error
	TriggerBuild     func(ctx context.Context, opts store.BuildOptions) (store.BuildResult, error)
	EnsureNeverIndex func(dataDir string) (bool, error)
	RemoveNeverIndex func(dataDir string) error
}

// Model is the root Bubble Tea v2 tea.Model for Obelisk TUI.
type Model struct {
	opts  Options
	theme Theme

	ctx    context.Context
	cancel context.CancelFunc

	store *store.Store
	paths store.ObeliskPaths

	watchMu      sync.Mutex
	watcher      *store.Watcher
	walUpdates   int
	lastWALEvent store.ChangeEvent
	walErr       error

	width  int
	height int

	activeTab Tab
	focus     Pane

	showHelp           bool
	showSubagentPicker bool
	subagentCursor     int

	// Shared search input for active tab (Sessions messages_fts / Memories memories_fts).
	searchInput  textinput.Model
	searchActive bool

	// Sessions state
	sources           []string
	sourceIdx         int
	projects          []string
	projectIdx        int
	sortAscending     bool
	includeQuiet      bool
	sessionQuery      string
	sessions          []store.SessionSummary
	sessionsTotal     int
	sessionCursor     int
	selectedSessionID string

	// Session detail + subagent drilldown state
	sessionDetail    store.SessionDetailSnapshot
	parentSubagents  []store.SubagentRef
	activeSubagentID string
	showThinking     bool
	sessionDetailErr error
	sessionVP        viewport.Model

	// Memories state
	memoryStatus     store.MemoryStatusFilter
	memoryQuery      string
	memories         []store.MemoryRecord
	memoryCursor     int
	selectedMemoryID string
	selectedMemory   *store.MemoryRecord
	memoryErr        error
	memoryVP         viewport.Model

	// Settings & stats state
	stats           store.StoreStats
	settingsStatus  store.SettingsStatus
	markers         indexMarkers
	settingsVP      viewport.Model
	buildRunning    bool
	lastBuildResult *store.BuildResult
	lastBuildErr    error

	// Footer status toast
	toast     string
	toastKind toastKind

	lastErr error
}

// New initializes a ready-to-render Obelisk TUI Model.
func New(opts Options) *Model {
	if opts.RevealPath == nil {
		opts.RevealPath = store.RevealPath
	}
	if opts.TriggerBuild == nil {
		opts.TriggerBuild = store.TriggerBuild
	}
	if opts.EnsureNeverIndex == nil {
		opts.EnsureNeverIndex = store.EnsureMetadataNeverIndex
	}
	if opts.RemoveNeverIndex == nil {
		opts.RemoveNeverIndex = store.RemoveMetadataNeverIndex
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}

	theme := DefaultTheme()
	ti := textinput.New()
	ti.Prompt = "/ "
	ti.Placeholder = "Search messages_fts…"
	ti.CharLimit = 256
	ti.SetStyles(theme.SearchInput)

	ctx, cancel := context.WithCancel(context.Background())

	paths := opts.Paths
	if opts.Store != nil {
		paths = opts.Store.Paths()
	}

	sessionVP := viewport.New(viewport.WithWidth(64), viewport.WithHeight(24))
	sessionVP.SoftWrap = false
	sessionVP.MouseWheelEnabled = true

	memoryVP := viewport.New(viewport.WithWidth(64), viewport.WithHeight(24))
	memoryVP.SoftWrap = false
	memoryVP.MouseWheelEnabled = true

	settingsVP := viewport.New(viewport.WithWidth(100), viewport.WithHeight(24))
	settingsVP.SoftWrap = false
	settingsVP.MouseWheelEnabled = true

	initialTab := TabSessions
	if opts.Store == nil {
		initialTab = TabSettings
	}

	m := &Model{
		opts:         opts,
		theme:        theme,
		ctx:          ctx,
		cancel:       cancel,
		store:        opts.Store,
		paths:        paths,
		width:        defaultTermWidth,
		height:       defaultTermHeight,
		activeTab:    initialTab,
		focus:        PaneList,
		searchInput:  ti,
		sources:      []string{"all"},
		projects:     []string{"all"},
		memoryStatus: store.MemoryStatusActive,
		sessionVP:    sessionVP,
		memoryVP:     memoryVP,
		settingsVP:   settingsVP,
	}

	m.syncLayoutMetrics()
	m.refreshAll(false)

	if opts.Store == nil {
		m.setToast(toastInfo, "Database not found yet — press b to run obelisk --build")
	}

	return m
}

// Init starts live WAL watching when a store is attached and watching is enabled.
func (m *Model) Init() tea.Cmd {
	if m.store == nil || m.opts.DisableWatch {
		return nil
	}
	w, err := m.ensureWatcher()
	if err != nil {
		m.walErr = err
		return nil
	}
	return waitForWALEvent(w)
}

// Close stops any active WAL watcher and cancels background contexts. Close is idempotent.
func (m *Model) Close() error {
	if m == nil {
		return nil
	}
	if m.cancel != nil {
		m.cancel()
	}
	m.watchMu.Lock()
	w := m.watcher
	m.watcher = nil
	m.watchMu.Unlock()
	if w != nil {
		return w.Close()
	}
	return nil
}

// Update handles Bubble Tea v2 messages (keys, resize, mouse, live WAL, async build/reveal).
func (m *Model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width = max(msg.Width, minTermWidth)
		m.height = max(msg.Height, minTermHeight)
		m.syncLayoutMetrics()
		m.renderActiveDetailViewport(true)
		m.renderMemoryDetailViewport(true)
		m.renderSettingsViewport(true)
		return m, nil

	case WALChangedMsg:
		m.walUpdates++
		m.lastWALEvent = msg.Event
		m.refreshAll(true)
		m.setToast(toastInfo, fmt.Sprintf("WAL live update #%d (%s)", m.walUpdates, nonEmpty(msg.Event.Reason, "changed")))
		return m, waitForWALEvent(m.currentWatcher())

	case BuildFinishedMsg:
		m.buildRunning = false
		res := msg.Result
		m.lastBuildResult = &res
		m.lastBuildErr = msg.Err
		var nextCmd tea.Cmd
		if msg.Err != nil {
			m.setToast(toastErr, fmt.Sprintf("Build failed (exit %d): %v", res.ExitCode, msg.Err))
		} else {
			m.setToast(toastOK, fmt.Sprintf("Index build completed in %s", res.Duration.Round(time.Millisecond)))
			// If we launched in missing-DB mode and build created the DB, attach it seamlessly.
			if m.store == nil && m.opts.OpenStore != nil {
				if opened, openErr := m.opts.OpenStore(m.ctx); openErr == nil && opened != nil {
					m.store = opened
					m.paths = opened.Paths()
					m.opts.MissingDBErr = nil
					if !m.opts.DisableWatch {
						if w, wErr := m.ensureWatcher(); wErr == nil {
							nextCmd = waitForWALEvent(w)
						}
					}
				}
			}
		}
		m.refreshAll(true)
		return m, nextCmd

	case RevealFinishedMsg:
		if msg.Err != nil {
			m.setToast(toastErr, fmt.Sprintf("Reveal failed: %v", msg.Err))
		} else {
			m.setToast(toastOK, "Revealed "+msg.Path)
		}
		return m, nil

	case tea.MouseWheelMsg:
		return m.handleMouseWheel(msg)

	case tea.KeyPressMsg:
		return m.handleKeyPress(msg)
	}

	return m, nil
}

func (m *Model) handleMouseWheel(msg tea.MouseWheelMsg) (tea.Model, tea.Cmd) {
	if m.showHelp || m.showSubagentPicker {
		return m, nil
	}
	var cmd tea.Cmd
	switch m.activeTab {
	case TabSessions:
		m.sessionVP, cmd = m.sessionVP.Update(msg)
	case TabMemories:
		m.memoryVP, cmd = m.memoryVP.Update(msg)
	case TabSettings:
		m.settingsVP, cmd = m.settingsVP.Update(msg)
	}
	return m, cmd
}

func (m *Model) handleKeyPress(msg tea.KeyPressMsg) (tea.Model, tea.Cmd) {
	keyStr := msg.String()

	// Ctrl+C always exits cleanly from any mode.
	if keyStr == "ctrl+c" {
		_ = m.Close()
		return m, tea.Quit
	}

	// 1. Help modal intercepts keys when visible.
	if m.showHelp {
		switch keyStr {
		case "?", "esc", "enter", "q":
			m.showHelp = false
		}
		return m, nil
	}

	// 2. Subagent picker modal intercepts keys when visible.
	if m.showSubagentPicker {
		switch keyStr {
		case "esc", "backspace", "q":
			m.showSubagentPicker = false
		case "j", "down":
			if len(m.parentSubagents) > 0 {
				m.subagentCursor = (m.subagentCursor + 1) % len(m.parentSubagents)
			}
		case "k", "up":
			if len(m.parentSubagents) > 0 {
				m.subagentCursor = (m.subagentCursor - 1 + len(m.parentSubagents)) % len(m.parentSubagents)
			}
		case "enter", "a":
			if m.subagentCursor >= 0 && m.subagentCursor < len(m.parentSubagents) {
				target := m.parentSubagents[m.subagentCursor]
				m.showSubagentPicker = false
				m.openSubagent(target.AgentID)
			}
		}
		return m, nil
	}

	// 3. Active search input mode.
	if m.searchActive {
		switch keyStr {
		case "enter":
			m.commitSearchInput()
			return m, nil
		case "esc":
			m.clearSearchInput()
			return m, nil
		default:
			prevVal := m.searchInput.Value()
			var cmd tea.Cmd
			m.searchInput, cmd = m.searchInput.Update(msg)
			if m.searchInput.Value() != prevVal {
				m.applyLiveSearch(m.searchInput.Value())
			}
			return m, cmd
		}
	}

	// 4. Global normal-mode shortcuts.
	switch keyStr {
	case "q":
		_ = m.Close()
		return m, tea.Quit
	case "?":
		m.showHelp = true
		return m, nil
	case "1":
		m.switchTab(TabSessions)
		return m, nil
	case "2":
		m.switchTab(TabMemories)
		return m, nil
	case "3":
		m.switchTab(TabSettings)
		return m, nil
	case "r":
		m.refreshAll(true)
		m.setToast(toastInfo, "Refreshed from SQLite WAL snapshot")
		return m, nil
	case "tab":
		if m.activeTab == TabSessions || m.activeTab == TabMemories {
			if m.focus == PaneList {
				m.focus = PaneDetail
			} else {
				m.focus = PaneList
			}
		}
		return m, nil
	}

	// 5. Tab-specific shortcuts.
	switch m.activeTab {
	case TabSessions:
		return m.handleSessionsKey(keyStr)
	case TabMemories:
		return m.handleMemoriesKey(keyStr)
	case TabSettings:
		return m.handleSettingsKey(keyStr)
	}
	return m, nil
}

func (m *Model) handleSessionsKey(keyStr string) (tea.Model, tea.Cmd) {
	switch keyStr {
	case "/":
		m.activateSearch("Search messages_fts…", m.sessionQuery)
		return m, textinput.Blink

	case "s":
		if len(m.sources) > 1 {
			m.sourceIdx = (m.sourceIdx + 1) % len(m.sources)
			m.reloadProjectsForCurrentSource()
			m.reloadSessions(false)
			m.setToast(toastInfo, "Source filter: "+m.currentSource())
		}
		return m, nil

	case "p":
		if len(m.projects) > 1 {
			m.projectIdx = (m.projectIdx + 1) % len(m.projects)
			m.reloadSessions(false)
			m.setToast(toastInfo, "Project filter: "+m.currentProject())
		}
		return m, nil

	case "o":
		m.sortAscending = !m.sortAscending
		m.reloadSessions(true)
		if m.sortAscending {
			m.setToast(toastInfo, "Sort order: Oldest first")
		} else {
			m.setToast(toastInfo, "Sort order: Newest first")
		}
		return m, nil

	case "i":
		m.includeQuiet = !m.includeQuiet
		m.reloadSessions(true)
		if m.includeQuiet {
			m.setToast(toastInfo, "Showing untitled/quiet sessions")
		} else {
			m.setToast(toastInfo, "Hiding untitled/quiet sessions")
		}
		return m, nil

	case "t":
		m.showThinking = !m.showThinking
		m.renderActiveDetailViewport(true)
		if m.showThinking {
			m.setToast(toastInfo, "Thinking blocks expanded")
		} else {
			m.setToast(toastInfo, "Thinking blocks collapsed")
		}
		return m, nil

	case "a":
		m.triggerSubagentAction()
		return m, nil

	case "esc":
		if m.activeSubagentID != "" {
			m.exitSubagent()
			return m, nil
		}
		if !m.isWide() && m.focus == PaneDetail {
			m.focus = PaneList
			return m, nil
		}
		if m.sessionQuery != "" {
			m.sessionQuery = ""
			m.searchInput.SetValue("")
			m.reloadSessions(false)
			m.setToast(toastInfo, "Cleared search filter")
		}
		return m, nil

	case "backspace":
		if m.activeSubagentID != "" {
			m.exitSubagent()
			return m, nil
		}
		if !m.isWide() && m.focus == PaneDetail {
			m.focus = PaneList
		}
		return m, nil
	}

	if m.focus == PaneList {
		switch keyStr {
		case "j", "down":
			if len(m.sessions) > 0 && m.sessionCursor < len(m.sessions)-1 {
				m.sessionCursor++
				m.selectSessionAtCursor(false)
			}
		case "k", "up":
			if len(m.sessions) > 0 && m.sessionCursor > 0 {
				m.sessionCursor--
				m.selectSessionAtCursor(false)
			}
		case "g", "home":
			if len(m.sessions) > 0 && m.sessionCursor != 0 {
				m.sessionCursor = 0
				m.selectSessionAtCursor(false)
			}
		case "G", "end":
			if len(m.sessions) > 0 && m.sessionCursor != len(m.sessions)-1 {
				m.sessionCursor = len(m.sessions) - 1
				m.selectSessionAtCursor(false)
			}
		case "enter", "l", "right":
			if len(m.sessions) > 0 {
				m.selectSessionAtCursor(true)
				m.focus = PaneDetail
			}
		case "pgdown", "ctrl+d":
			m.sessionVP.HalfPageDown()
		case "pgup", "ctrl+u":
			m.sessionVP.HalfPageUp()
		}
		return m, nil
	}

	// PaneDetail scrolling
	switch keyStr {
	case "j", "down":
		m.sessionVP.ScrollDown(2)
	case "k", "up":
		m.sessionVP.ScrollUp(2)
	case "d", "ctrl+d", "pgdown", " ":
		m.sessionVP.HalfPageDown()
	case "u", "ctrl+u", "pgup":
		m.sessionVP.HalfPageUp()
	case "g", "home":
		m.sessionVP.GotoTop()
	case "G", "end":
		m.sessionVP.GotoBottom()
	case "h", "left":
		m.focus = PaneList
	}
	return m, nil
}

func (m *Model) handleMemoriesKey(keyStr string) (tea.Model, tea.Cmd) {
	switch keyStr {
	case "/":
		m.activateSearch("Search memories_fts…", m.memoryQuery)
		return m, textinput.Blink

	case "m":
		switch m.memoryStatus {
		case store.MemoryStatusActive:
			m.memoryStatus = store.MemoryStatusArchived
		case store.MemoryStatusArchived:
			m.memoryStatus = store.MemoryStatusAll
		default:
			m.memoryStatus = store.MemoryStatusActive
		}
		m.reloadMemories(false)
		m.setToast(toastInfo, "Memories filter: "+string(m.memoryStatus))
		return m, nil

	case "g":
		m.jumpToMemoryProvenance()
		return m, nil

	case "esc":
		if !m.isWide() && m.focus == PaneDetail {
			m.focus = PaneList
			return m, nil
		}
		if m.memoryQuery != "" {
			m.memoryQuery = ""
			m.searchInput.SetValue("")
			m.reloadMemories(false)
			m.setToast(toastInfo, "Cleared memory search")
		}
		return m, nil

	case "backspace":
		if !m.isWide() && m.focus == PaneDetail {
			m.focus = PaneList
		}
		return m, nil
	}

	if m.focus == PaneList {
		switch keyStr {
		case "j", "down":
			if len(m.memories) > 0 && m.memoryCursor < len(m.memories)-1 {
				m.memoryCursor++
				m.selectMemoryAtCursor(false)
			}
		case "k", "up":
			if len(m.memories) > 0 && m.memoryCursor > 0 {
				m.memoryCursor--
				m.selectMemoryAtCursor(false)
			}
		case "home":
			if len(m.memories) > 0 && m.memoryCursor != 0 {
				m.memoryCursor = 0
				m.selectMemoryAtCursor(false)
			}
		case "G", "end":
			if len(m.memories) > 0 && m.memoryCursor != len(m.memories)-1 {
				m.memoryCursor = len(m.memories) - 1
				m.selectMemoryAtCursor(false)
			}
		case "enter", "l", "right":
			if len(m.memories) > 0 {
				m.selectMemoryAtCursor(true)
				m.focus = PaneDetail
			}
		case "pgdown", "ctrl+d":
			m.memoryVP.HalfPageDown()
		case "pgup", "ctrl+u":
			m.memoryVP.HalfPageUp()
		}
		return m, nil
	}

	switch keyStr {
	case "j", "down":
		m.memoryVP.ScrollDown(2)
	case "k", "up":
		m.memoryVP.ScrollUp(2)
	case "d", "ctrl+d", "pgdown", " ":
		m.memoryVP.HalfPageDown()
	case "u", "ctrl+u", "pgup":
		m.memoryVP.HalfPageUp()
	case "home":
		m.memoryVP.GotoTop()
	case "G", "end":
		m.memoryVP.GotoBottom()
	case "h", "left":
		m.focus = PaneList
	}
	return m, nil
}

func (m *Model) handleSettingsKey(keyStr string) (tea.Model, tea.Cmd) {
	switch keyStr {
	case "n":
		m.toggleNeverIndex()
		return m, nil
	case "f":
		return m, m.triggerRevealCmd()
	case "b":
		return m, m.triggerBuildCmd()
	case "j", "down":
		m.settingsVP.ScrollDown(2)
	case "k", "up":
		m.settingsVP.ScrollUp(2)
	case "d", "ctrl+d", "pgdown", " ":
		m.settingsVP.HalfPageDown()
	case "u", "ctrl+u", "pgup":
		m.settingsVP.HalfPageUp()
	case "g", "home":
		m.settingsVP.GotoTop()
	case "G", "end":
		m.settingsVP.GotoBottom()
	}
	return m, nil
}

func (m *Model) switchTab(tab Tab) {
	if m.activeTab == tab {
		return
	}
	m.activeTab = tab
	if tab == TabSettings {
		m.refreshSettings()
		m.renderSettingsViewport(true)
	} else {
		m.focus = PaneList
	}
}

func (m *Model) activateSearch(placeholder, value string) {
	m.searchActive = true
	m.focus = PaneList
	m.searchInput.Placeholder = placeholder
	m.searchInput.SetValue(value)
	m.searchInput.CursorEnd()
	m.searchInput.Focus()
}

func (m *Model) commitSearchInput() {
	val := strings.TrimSpace(m.searchInput.Value())
	m.searchActive = false
	m.searchInput.Blur()
	switch m.activeTab {
	case TabSessions:
		m.sessionQuery = val
		m.reloadSessions(false)
	case TabMemories:
		m.memoryQuery = val
		m.reloadMemories(false)
	}
}

func (m *Model) clearSearchInput() {
	m.searchActive = false
	m.searchInput.Blur()
	m.searchInput.SetValue("")
	switch m.activeTab {
	case TabSessions:
		m.sessionQuery = ""
		m.reloadSessions(false)
	case TabMemories:
		m.memoryQuery = ""
		m.reloadMemories(false)
	}
}

func (m *Model) applyLiveSearch(val string) {
	trimmed := strings.TrimSpace(val)
	switch m.activeTab {
	case TabSessions:
		if trimmed != m.sessionQuery {
			m.sessionQuery = trimmed
			m.reloadSessions(false)
		}
	case TabMemories:
		if trimmed != m.memoryQuery {
			m.memoryQuery = trimmed
			m.reloadMemories(false)
		}
	}
}

func (m *Model) triggerSubagentAction() {
	if m.store == nil || m.selectedSessionID == "" {
		return
	}
	subs := m.parentSubagents
	if len(subs) == 0 && len(m.sessionDetail.Subagents) > 0 {
		subs = m.sessionDetail.Subagents
	}
	if len(subs) == 0 {
		m.setToast(toastInfo, "No subagents recorded for this session")
		return
	}
	if len(subs) == 1 {
		if m.activeSubagentID == subs[0].AgentID {
			m.exitSubagent()
			return
		}
		m.openSubagent(subs[0].AgentID)
		return
	}
	// Multiple subagents: open picker pre-positioned on current subagent (or first).
	m.subagentCursor = 0
	for i, sub := range subs {
		if sub.AgentID == m.activeSubagentID {
			m.subagentCursor = i
			break
		}
	}
	m.showSubagentPicker = true
}

func (m *Model) openSubagent(agentID string) {
	if m.store == nil || m.selectedSessionID == "" || agentID == "" {
		return
	}
	snap, err := m.store.GetSubagentDetail(m.ctx, m.selectedSessionID, agentID)
	if err != nil {
		m.sessionDetailErr = err
		m.setToast(toastErr, fmt.Sprintf("Load subagent %s: %v", agentID, err))
		return
	}
	m.sessionDetailErr = nil
	m.activeSubagentID = agentID
	m.sessionDetail = snap
	m.focus = PaneDetail
	m.renderActiveDetailViewport(false)
	m.setToast(toastInfo, "Inspecting subagent "+agentID+" (Esc to return)")
}

func (m *Model) exitSubagent() {
	if m.activeSubagentID == "" {
		return
	}
	m.activeSubagentID = ""
	m.loadCurrentSessionDetail(false)
	m.setToast(toastInfo, "Returned to parent session")
}

func (m *Model) jumpToMemoryProvenance() {
	if m.store == nil || m.selectedMemory == nil {
		return
	}
	targetSessionID := strings.TrimSpace(m.selectedMemory.SessionID)
	if targetSessionID == "" {
		m.setToast(toastInfo, "Selected memory has no source session provenance")
		return
	}

	m.activeTab = TabSessions
	m.activeSubagentID = ""

	// Try finding the session in the current filtered catalogue first.
	foundIdx := m.findSessionIndex(targetSessionID)
	if foundIdx < 0 {
		// Clear restrictive filters so the provenance session is guaranteed visible.
		m.sourceIdx = 0
		m.reloadProjectsForCurrentSource()
		m.projectIdx = 0
		m.sessionQuery = ""
		m.searchInput.SetValue("")
		m.reloadSessions(false)
		foundIdx = m.findSessionIndex(targetSessionID)
	}
	if foundIdx < 0 && !m.includeQuiet {
		// Provenance may point at a quiet/untitled session.
		m.includeQuiet = true
		m.reloadSessions(false)
		foundIdx = m.findSessionIndex(targetSessionID)
	}

	if foundIdx >= 0 {
		m.sessionCursor = foundIdx
		m.selectedSessionID = targetSessionID
		m.loadCurrentSessionDetail(false)
		m.focus = PaneDetail
		m.setToast(toastOK, "Opened provenance session "+targetSessionID)
		return
	}

	// Fallback: load session detail directly even if outside catalogue limit.
	m.selectedSessionID = targetSessionID
	m.loadCurrentSessionDetail(false)
	m.focus = PaneDetail
	if m.sessionDetailErr != nil {
		m.setToast(toastErr, fmt.Sprintf("Source session %s unavailable: %v", targetSessionID, m.sessionDetailErr))
		return
	}
	m.setToast(toastOK, "Opened provenance session "+targetSessionID)
}

func (m *Model) toggleNeverIndex() {
	dataDir := m.paths.DataDir
	if strings.TrimSpace(dataDir) == "" {
		m.setToast(toastErr, "Cannot toggle .metadata_never_index: data directory is unknown")
		return
	}
	if m.settingsStatus.MetadataNeverIndexPresent {
		if err := m.opts.RemoveNeverIndex(dataDir); err != nil {
			m.setToast(toastErr, fmt.Sprintf("Remove .metadata_never_index failed: %v", err))
			return
		}
		m.setToast(toastOK, "Removed .metadata_never_index (Spotlight indexing allowed)")
	} else {
		created, err := m.opts.EnsureNeverIndex(dataDir)
		if err != nil {
			m.setToast(toastErr, fmt.Sprintf("Create .metadata_never_index failed: %v", err))
			return
		}
		if created {
			m.setToast(toastOK, "Created .metadata_never_index (Spotlight excluded)")
		} else {
			m.setToast(toastInfo, ".metadata_never_index already present")
		}
	}
	m.refreshSettings()
	m.renderSettingsViewport(true)
}

func (m *Model) triggerRevealCmd() tea.Cmd {
	target := m.paths.DBPath
	if _, err := os.Stat(target); err != nil && m.paths.DataDir != "" {
		target = m.paths.DataDir
	}
	if strings.TrimSpace(target) == "" {
		m.setToast(toastErr, "No database or data directory path resolved")
		return nil
	}
	revealFn := m.opts.RevealPath
	m.setToast(toastInfo, "Revealing "+target+"…")
	return func() tea.Msg {
		err := revealFn(target)
		return RevealFinishedMsg{Path: target, Err: err}
	}
}

func (m *Model) triggerBuildCmd() tea.Cmd {
	if m.buildRunning {
		m.setToast(toastInfo, "Index build is already running…")
		return nil
	}
	m.buildRunning = true
	m.lastBuildErr = nil
	m.setToast(toastInfo, "Running obelisk --build…")
	m.renderSettingsViewport(true)

	buildFn := m.opts.TriggerBuild
	buildOpts := store.BuildOptions{}
	if m.paths.Layout == store.LayoutCustom && m.paths.DataDir != "" {
		buildOpts.ObeliskHome = m.paths.DataDir
	}
	ctx := m.ctx
	return func() tea.Msg {
		res, err := buildFn(ctx, buildOpts)
		return BuildFinishedMsg{Result: res, Err: err}
	}
}

// refreshAll reloads all store-backed views cleanly.
func (m *Model) refreshAll(preserveScroll bool) {
	m.refreshSettings()
	if m.store == nil {
		m.renderSettingsViewport(preserveScroll)
		return
	}

	if stats, err := m.store.GetStats(m.ctx, ""); err == nil {
		m.stats = stats
	}

	m.reloadSources()
	m.reloadProjectsForCurrentSource()
	m.reloadSessions(preserveScroll)
	m.reloadMemories(preserveScroll)
	m.renderSettingsViewport(preserveScroll)
}

func (m *Model) reloadSources() {
	if m.store == nil {
		return
	}
	prev := m.currentSource()
	counts, err := m.store.ListSources(m.ctx)
	if err != nil {
		return
	}
	next := make([]string, 0, len(counts)+1)
	next = append(next, "all")
	for _, sc := range counts {
		if sc.Source != "" {
			next = append(next, sc.Source)
		}
	}
	m.sources = next
	m.sourceIdx = 0
	for i, s := range next {
		if s == prev {
			m.sourceIdx = i
			break
		}
	}
}

func (m *Model) reloadProjectsForCurrentSource() {
	if m.store == nil {
		return
	}
	prev := m.currentProject()
	projs, err := m.store.ListProjects(m.ctx, m.currentSource())
	if err != nil {
		return
	}
	next := make([]string, 0, len(projs)+1)
	next = append(next, "all")
	for _, p := range projs {
		if p.Project != "" {
			next = append(next, p.Project)
		}
	}
	m.projects = next
	m.projectIdx = 0
	for i, p := range next {
		if p == prev {
			m.projectIdx = i
			break
		}
	}
}

func (m *Model) reloadSessions(preserveScroll bool) {
	if m.store == nil {
		return
	}
	prevID := m.selectedSessionID
	res, err := m.store.ListSessions(m.ctx, store.SessionCatalogueFilter{
		Source:       m.currentSource(),
		Project:      m.currentProject(),
		Query:        m.sessionQuery,
		IncludeQuiet: m.includeQuiet,
		Ascending:    m.sortAscending,
		Limit:        defaultCatalogueLimit,
	})
	if err != nil {
		m.lastErr = err
		m.setToast(toastErr, fmt.Sprintf("Query sessions failed: %v", err))
		return
	}
	m.lastErr = nil
	m.sessions = res.Sessions
	m.sessionsTotal = res.Total

	if len(m.sessions) == 0 {
		m.sessionCursor = 0
		m.selectedSessionID = ""
		m.activeSubagentID = ""
		m.parentSubagents = nil
		m.sessionDetail = store.SessionDetailSnapshot{}
		m.renderActiveDetailViewport(false)
		return
	}

	nextIdx := 0
	if prevID != "" {
		if idx := m.findSessionIndex(prevID); idx >= 0 {
			nextIdx = idx
		}
	}
	m.sessionCursor = nextIdx
	sameSession := m.sessions[nextIdx].ID == prevID
	m.selectedSessionID = m.sessions[nextIdx].ID
	if !sameSession {
		m.activeSubagentID = ""
		preserveScroll = false
	}
	m.loadCurrentSessionDetail(preserveScroll)
}

func (m *Model) selectSessionAtCursor(preserveIfSame bool) {
	if m.sessionCursor < 0 || m.sessionCursor >= len(m.sessions) {
		return
	}
	targetID := m.sessions[m.sessionCursor].ID
	if targetID == m.selectedSessionID && preserveIfSame && m.sessionDetail.Session != nil {
		return
	}
	m.selectedSessionID = targetID
	m.activeSubagentID = ""
	m.loadCurrentSessionDetail(false)
}

func (m *Model) loadCurrentSessionDetail(preserveScroll bool) {
	if m.store == nil || m.selectedSessionID == "" {
		m.sessionDetail = store.SessionDetailSnapshot{}
		m.parentSubagents = nil
		m.renderActiveDetailViewport(false)
		return
	}

	if m.activeSubagentID != "" {
		if subs, err := m.store.ListSubagents(m.ctx, m.selectedSessionID); err == nil {
			m.parentSubagents = subs
		}
		snap, err := m.store.GetSubagentDetail(m.ctx, m.selectedSessionID, m.activeSubagentID)
		if err != nil {
			// If subagent vanished on refresh, cleanly fall back to parent session.
			if errors.Is(err, store.ErrNotFound) {
				m.activeSubagentID = ""
			} else {
				m.sessionDetailErr = err
				m.renderActiveDetailViewport(preserveScroll)
				return
			}
		} else {
			m.sessionDetailErr = nil
			m.sessionDetail = snap
			m.renderActiveDetailViewport(preserveScroll)
			return
		}
	}

	snap, err := m.store.GetSessionDetail(m.ctx, m.selectedSessionID)
	if err != nil {
		m.sessionDetailErr = err
		m.sessionDetail = store.SessionDetailSnapshot{}
		m.parentSubagents = nil
		m.renderActiveDetailViewport(false)
		return
	}
	m.sessionDetailErr = nil
	m.sessionDetail = snap
	m.parentSubagents = snap.Subagents
	m.renderActiveDetailViewport(preserveScroll)
}

func (m *Model) reloadMemories(preserveScroll bool) {
	if m.store == nil {
		return
	}
	prevID := m.selectedMemoryID
	items, err := m.store.ListMemories(m.ctx, store.MemoryFilter{
		Status: m.memoryStatus,
		Query:  m.memoryQuery,
		Limit:  defaultMemoryLimit,
	})
	if err != nil {
		m.memoryErr = err
		m.memories = nil
		m.selectedMemory = nil
		m.renderMemoryDetailViewport(false)
		return
	}
	m.memoryErr = nil
	m.memories = items
	if len(m.memories) == 0 {
		m.memoryCursor = 0
		m.selectedMemoryID = ""
		m.selectedMemory = nil
		m.renderMemoryDetailViewport(false)
		return
	}
	nextIdx := 0
	if prevID != "" {
		for i, mem := range m.memories {
			if mem.ID == prevID {
				nextIdx = i
				break
			}
		}
	}
	m.memoryCursor = nextIdx
	sameMemory := m.memories[nextIdx].ID == prevID
	if !sameMemory {
		preserveScroll = false
	}
	m.selectMemoryAtCursor(preserveScroll)
}

func (m *Model) selectMemoryAtCursor(preserveScroll bool) {
	if m.memoryCursor < 0 || m.memoryCursor >= len(m.memories) {
		m.selectedMemory = nil
		m.selectedMemoryID = ""
		m.renderMemoryDetailViewport(false)
		return
	}
	mem := m.memories[m.memoryCursor]
	m.selectedMemoryID = mem.ID
	m.selectedMemory = &mem
	m.renderMemoryDetailViewport(preserveScroll)
}

func (m *Model) refreshSettings() {
	if m.store != nil {
		m.settingsStatus = m.store.SettingsStatus(m.ctx)
		m.paths = m.settingsStatus.Paths
		m.markers = readIndexMarkers(m.ctx, m.store.DB())
		return
	}

	// Missing-DB fallback: inspect filesystem paths directly without creating files.
	status := store.SettingsStatus{
		Paths:         m.paths,
		DriverName:    store.DriverName,
		DriverVersion: store.DriverVersion,
		ReadOnly:      true,
	}
	if fi, err := os.Stat(m.paths.DBPath); err == nil {
		status.DBExists = true
		status.DBSizeBytes = fi.Size()
	}
	if fi, err := os.Stat(m.paths.DBPath + "-wal"); err == nil {
		status.WALExists = true
		status.WALSizeBytes = fi.Size()
	}
	if _, err := os.Stat(m.paths.DBPath + "-shm"); err == nil {
		status.SHMExists = true
	}
	if _, err := os.Stat(m.paths.WriterLockPath); err == nil {
		status.WriterLockExists = true
	}
	if _, err := os.Stat(m.paths.MetadataNeverIndexPath); err == nil {
		status.MetadataNeverIndexPresent = true
	}
	m.settingsStatus = status
	m.markers = indexMarkers{}
}

func readIndexMarkers(ctx context.Context, db *sql.DB) indexMarkers {
	if db == nil {
		return indexMarkers{}
	}
	rows, err := db.QueryContext(ctx,
		`SELECT jsonl_path, mtime FROM index_state WHERE jsonl_path IN ('__app_heartbeat__', '__last_build__')`)
	if err != nil {
		return indexMarkers{}
	}
	defer rows.Close()

	var markers indexMarkers
	for rows.Next() {
		var key string
		var mtime float64
		if err := rows.Scan(&key, &mtime); err != nil {
			continue
		}
		switch key {
		case "__app_heartbeat__":
			markers.HasHeartbeat = true
			markers.HeartbeatMs = int64(mtime)
		case "__last_build__":
			markers.HasLastBuild = true
			markers.LastBuildMs = int64(mtime)
		}
	}
	return markers
}

func (m *Model) ensureWatcher() (*store.Watcher, error) {
	m.watchMu.Lock()
	defer m.watchMu.Unlock()
	if m.watcher != nil {
		return m.watcher, nil
	}
	if m.store == nil {
		return nil, nil
	}
	w, err := m.store.Watch(m.ctx, store.WatcherOptions{
		Interval: m.opts.WatchInterval,
		Debounce: m.opts.WatchDebounce,
	})
	if err != nil {
		return nil, err
	}
	m.watcher = w
	return w, nil
}

func (m *Model) currentWatcher() *store.Watcher {
	m.watchMu.Lock()
	defer m.watchMu.Unlock()
	return m.watcher
}

func waitForWALEvent(w *store.Watcher) tea.Cmd {
	if w == nil {
		return nil
	}
	return func() tea.Msg {
		ev, ok := <-w.Events()
		if !ok {
			return nil
		}
		return WALChangedMsg{Event: ev}
	}
}

func (m *Model) findSessionIndex(id string) int {
	for i, s := range m.sessions {
		if s.ID == id {
			return i
		}
	}
	return -1
}

func (m *Model) currentSource() string {
	if m.sourceIdx >= 0 && m.sourceIdx < len(m.sources) {
		return m.sources[m.sourceIdx]
	}
	return "all"
}

func (m *Model) currentProject() string {
	if m.projectIdx >= 0 && m.projectIdx < len(m.projects) {
		return m.projects[m.projectIdx]
	}
	return "all"
}

func (m *Model) isWide() bool {
	return m.width >= WideLayoutMinWidth
}

func (m *Model) setToast(kind toastKind, text string) {
	m.toastKind = kind
	m.toast = text
}

// Layout geometry helpers keep panes, viewports, and inputs tightly aligned.
func (m *Model) bodyHeight() int {
	// 2 lines header + 1 line footer = 3 lines chrome.
	return max(m.height-3, 8)
}

func (m *Model) listPaneWidth() int {
	if !m.isWide() {
		return m.width
	}
	w := m.width * 38 / 100
	if w < 38 {
		w = 38
	}
	if w > 54 {
		w = 54
	}
	if m.width-w-1 < 50 {
		w = max(m.width-51, 32)
	}
	return w
}

func (m *Model) detailPaneWidth() int {
	if !m.isWide() {
		return m.width
	}
	return max(m.width-m.listPaneWidth()-1, 36)
}

func (m *Model) detailInnerWidth() int {
	// Border (2) + horizontal padding (2) = 4 cols frame.
	return max(m.detailPaneWidth()-4, 24)
}

func (m *Model) settingsInnerWidth() int {
	return max(m.width-4, 30)
}

func (m *Model) syncLayoutMetrics() {
	bodyH := m.bodyHeight()
	// Detail pane frame (2 border rows) + sticky header (3 rows) + divider (1 row) = 6 rows.
	detailVPH := max(bodyH-6, 4)
	detailVPW := m.detailInnerWidth()

	m.sessionVP.SetWidth(detailVPW)
	m.sessionVP.SetHeight(detailVPH)

	m.memoryVP.SetWidth(detailVPW)
	m.memoryVP.SetHeight(detailVPH)

	// Settings pane frame (2 border rows) + title (1) + divider (1) = 4 rows.
	m.settingsVP.SetWidth(m.settingsInnerWidth())
	m.settingsVP.SetHeight(max(bodyH-4, 4))

	// Search input inside list pane: inner width minus prompt "/ ".
	listInner := max(m.listPaneWidth()-4, 16)
	m.searchInput.SetWidth(max(listInner-3, 10))
}

func nonEmpty(v, fallback string) string {
	if strings.TrimSpace(v) == "" {
		return fallback
	}
	return v
}

// Read-only state accessors for clean programmatic inspection and tests.

// ActiveTab returns the currently active workspace tab.
func (m *Model) ActiveTab() Tab { return m.activeTab }

// FocusPane returns which pane currently holds focus.
func (m *Model) FocusPane() Pane { return m.focus }

// SelectedSessionID returns the currently selected session ID, if any.
func (m *Model) SelectedSessionID() string { return m.selectedSessionID }

// ActiveSubagentID returns the currently inspected subagent ID, or empty when viewing main session.
func (m *Model) ActiveSubagentID() string { return m.activeSubagentID }

// ShowThinking reports whether thinking blocks are expanded.
func (m *Model) ShowThinking() bool { return m.showThinking }

// WALUpdates returns the count of live WAL refresh events processed.
func (m *Model) WALUpdates() int { return m.walUpdates }
