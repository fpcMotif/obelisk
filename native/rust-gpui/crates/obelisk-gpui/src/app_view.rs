// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{HashSet, VecDeque};
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::task::{Context as TaskContext, Poll, Waker};
use std::time::Duration;

use gpui::{
    App, Context, ElementId, Entity, FocusHandle, Focusable, KeyBinding, ListAlignment, ListState,
    MouseButton, Task, Window, actions, div, prelude::*, px, rgb,
};
use obelisk_store::{
    BuildTriggerResult, CatalogueQuery, FtsMessageHit, FtsSearchQuery, MemoryRecord, ObeliskPaths,
    ObeliskReadStore, PragmaDiagnostics, ProjectFacet, SessionDetailSnapshot, SessionSummary,
    SourceFilter, SourceStat, StorageEngine, StoreStats, SubagentRef, TimelineItem, WalWatchEvent,
    WalWatcherHandle, ensure_metadata_never_index, metadata_never_index_path, reveal_path,
    trigger_obelisk_build, warn_legacy_storage_ignored, watch_obelisk_wal,
};

use crate::text_input::{TextInput, TextInputEvent};
use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_HOVER, BG_PANEL, BORDER_HAIRLINE, FG_MUTED,
    FG_PRIMARY, FG_SUBTLE, WARNING_BG, WARNING_FG,
};

pub const CATALOGUE_PAGE_SIZE: usize = 100;
pub const MAX_CACHED_CATALOGUE_PAGES: usize = 8;

actions!(
    obelisk_app,
    [
        ViewSessions,
        ViewMemories,
        ViewSettings,
        FocusSearch,
        EscapeBack,
        RefreshStore,
        CloseWindow,
        QuitApp,
    ]
);

pub fn register_app_bindings(cx: &mut App) {
    cx.bind_keys([
        KeyBinding::new("cmd-1", ViewSessions, None),
        KeyBinding::new("ctrl-1", ViewSessions, None),
        KeyBinding::new("cmd-2", ViewMemories, None),
        KeyBinding::new("ctrl-2", ViewMemories, None),
        KeyBinding::new("cmd-3", ViewSettings, None),
        KeyBinding::new("ctrl-3", ViewSettings, None),
        KeyBinding::new("cmd-f", FocusSearch, None),
        KeyBinding::new("ctrl-f", FocusSearch, None),
        KeyBinding::new("escape", EscapeBack, None),
        KeyBinding::new("cmd-r", RefreshStore, None),
        KeyBinding::new("ctrl-r", RefreshStore, None),
        KeyBinding::new("cmd-w", CloseWindow, None),
        KeyBinding::new("cmd-q", QuitApp, None),
    ]);
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActiveTab {
    Sessions,
    Memories,
    Settings,
}

impl ActiveTab {
    pub fn label(self) -> &'static str {
        match self {
            Self::Sessions => "Sessions",
            Self::Memories => "Memories",
            Self::Settings => "Settings",
        }
    }

    pub fn shortcut_hint(self) -> &'static str {
        match self {
            Self::Sessions => "⌘1",
            Self::Memories => "⌘2",
            Self::Settings => "⌘3",
        }
    }
}

/// Bounded 8-page LRU cache (max 8 * 100 = 800 `SessionSummary` items resident in memory).
#[derive(Debug, Default)]
pub struct CatalogueLruCache {
    pages: VecDeque<(usize, Vec<SessionSummary>)>,
}

impl CatalogueLruCache {
    pub fn new() -> Self {
        Self {
            pages: VecDeque::with_capacity(MAX_CACHED_CATALOGUE_PAGES),
        }
    }

    pub fn has_page(&self, page_idx: usize) -> bool {
        self.pages.iter().any(|(idx, _)| *idx == page_idx)
    }

    pub fn insert_page(&mut self, page_idx: usize, rows: Vec<SessionSummary>) {
        if let Some(pos) = self.pages.iter().position(|(idx, _)| *idx == page_idx) {
            self.pages.remove(pos);
        }
        self.pages.push_front((page_idx, rows));
        while self.pages.len() > MAX_CACHED_CATALOGUE_PAGES {
            self.pages.pop_back();
        }
    }

    pub fn get_row(&mut self, row_idx: usize) -> Option<&SessionSummary> {
        let page_idx = row_idx / CATALOGUE_PAGE_SIZE;
        let slot = row_idx % CATALOGUE_PAGE_SIZE;
        let pos = self.pages.iter().position(|(idx, _)| *idx == page_idx)?;
        if pos != 0
            && let Some(entry) = self.pages.remove(pos)
        {
            self.pages.push_front(entry);
        }
        self.pages.front().and_then(|(_, rows)| rows.get(slot))
    }

    pub fn clear(&mut self) {
        self.pages.clear();
    }

    #[cfg(test)]
    pub fn cached_page_count(&self) -> usize {
        self.pages.len()
    }

    #[cfg(test)]
    pub fn resident_row_count(&self) -> usize {
        self.pages.iter().map(|(_, rows)| rows.len()).sum()
    }
}

pub struct SubagentViewState {
    pub agent_id: String,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub items: Vec<TimelineItem>,
    pub list_state: ListState,
}

struct WalBridgeQueue {
    events: VecDeque<WalWatchEvent>,
    closed: bool,
    waker: Option<Waker>,
}

struct WalBridgeShared {
    queue: Mutex<WalBridgeQueue>,
}

struct NextWalEvent(Arc<WalBridgeShared>);

impl Future for NextWalEvent {
    type Output = Option<WalWatchEvent>;

    fn poll(self: Pin<&mut Self>, cx: &mut TaskContext<'_>) -> Poll<Self::Output> {
        let mut guard = self.0.queue.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(mut latest) = guard.events.pop_front() {
            // Coalesce burst WAL frames that arrived before this foreground wake.
            while let Some(next) = guard.events.pop_front() {
                for path in next.changed_paths {
                    if !latest.changed_paths.contains(&path) {
                        latest.changed_paths.push(path);
                    }
                }
            }
            return Poll::Ready(Some(latest));
        }
        if guard.closed {
            return Poll::Ready(None);
        }
        guard.waker = Some(cx.waker().clone());
        Poll::Pending
    }
}

fn spawn_zero_idle_wal_bridge(rx: Receiver<WalWatchEvent>) -> Arc<WalBridgeShared> {
    let shared = Arc::new(WalBridgeShared {
        queue: Mutex::new(WalBridgeQueue {
            events: VecDeque::new(),
            closed: false,
            waker: None,
        }),
    });
    let shared_bg = Arc::clone(&shared);
    let _ = std::thread::Builder::new()
        .name("obelisk-wal-bridge".to_string())
        .spawn(move || {
            while let Ok(event) = rx.recv() {
                let waker = {
                    let mut guard = shared_bg.queue.lock().unwrap_or_else(|e| e.into_inner());
                    guard.events.push_back(event);
                    guard.waker.take()
                };
                if let Some(w) = waker {
                    w.wake();
                }
            }
            let waker = {
                let mut guard = shared_bg.queue.lock().unwrap_or_else(|e| e.into_inner());
                guard.closed = true;
                guard.waker.take()
            };
            if let Some(w) = waker {
                w.wake();
            }
        });
    shared
}

pub struct AppView {
    pub focus_handle: FocusHandle,
    pub paths: ObeliskPaths,
    pub db_path: PathBuf,
    pub legacy_warning: Option<String>,
    pub store: Option<ObeliskReadStore>,
    pub last_error: Option<String>,
    pub status_notice: Option<String>,
    pub active_tab: ActiveTab,

    // Sessions & FTS5 catalogue state
    pub sessions_search_input: Entity<TextInput>,
    pub sessions_query_text: String,
    pub source_filter: SourceFilter,
    pub project_filter: Option<String>,
    pub quiet_mode: bool,
    pub sources: Vec<SourceStat>,
    pub projects: Vec<ProjectFacet>,
    pub catalogue_total: usize,
    pub catalogue_cache: CatalogueLruCache,
    pub last_visible_page: usize,
    pub fts_hits: Vec<FtsMessageHit>,
    pub fts_panel_collapsed: bool,

    // Active session timeline & subagent drilldown state
    pub selected_session_id: Option<String>,
    pub active_session: Option<SessionDetailSnapshot>,
    pub timeline_list_state: ListState,
    pub summaries_expanded: bool,
    pub expanded_keys: HashSet<String>,
    pub highlighted_message_uuid: Option<String>,
    pub subagent_stack: Vec<SubagentViewState>,

    // Memories view state
    pub memories_search_input: Entity<TextInput>,
    pub memories_query_text: String,
    pub memories_show_archived: bool,
    pub memories_project_filter: Option<String>,
    pub all_memories: Vec<MemoryRecord>,
    pub filtered_memories: Vec<MemoryRecord>,
    pub active_memories_count: usize,
    pub archived_memories_count: usize,
    pub selected_memory_id: Option<String>,

    // Settings & diagnostics state
    pub metadata_never_index_present: bool,
    pub pragmas: Option<PragmaDiagnostics>,
    pub stats: StoreStats,
    pub build_in_progress: bool,
    pub last_build_result: Option<BuildTriggerResult>,

    // Event-driven WAL watcher state (zero idle timers)
    _wal_watcher: Option<WalWatcherHandle>,
    _wal_task: Option<Task<()>>,
    pub wal_refresh_count: u64,
}

impl Focusable for AppView {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl AppView {
    pub fn new(
        paths: ObeliskPaths,
        db_override: Option<PathBuf>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let focus_handle = cx.focus_handle();
        window.focus(&focus_handle, cx);

        let sessions_search_input = cx.new(|cx| {
            TextInput::new(
                "sessions-search-input",
                "Search sessions & messages_fts… (⌘F)",
                cx,
            )
        });
        let memories_search_input = cx.new(|cx| {
            TextInput::new(
                "memories-search-input",
                "Search durable memories & markdown… (⌘F)",
                cx,
            )
        });

        cx.subscribe(
            &sessions_search_input,
            |this, _input, event: &TextInputEvent, cx| match event {
                TextInputEvent::Changed(text) => {
                    this.on_sessions_query_changed(text.to_string(), cx);
                }
            },
        )
        .detach();

        cx.subscribe(
            &memories_search_input,
            |this, _input, event: &TextInputEvent, cx| match event {
                TextInputEvent::Changed(text) => {
                    this.on_memories_query_changed(text.to_string(), cx);
                }
            },
        )
        .detach();

        let db_path = db_override.unwrap_or_else(|| paths.db_path.clone());
        let legacy_warning = warn_legacy_storage_ignored(&paths, |p| p.exists());
        let metadata_never_index_present = metadata_never_index_path(&paths.data_dir).exists();

        let mut app = Self {
            focus_handle,
            paths,
            db_path,
            legacy_warning,
            store: None,
            last_error: None,
            status_notice: None,
            active_tab: ActiveTab::Sessions,
            sessions_search_input,
            sessions_query_text: String::new(),
            source_filter: SourceFilter::All,
            project_filter: None,
            quiet_mode: false,
            sources: Vec::new(),
            projects: Vec::new(),
            catalogue_total: 0,
            catalogue_cache: CatalogueLruCache::new(),
            last_visible_page: 0,
            fts_hits: Vec::new(),
            fts_panel_collapsed: false,
            selected_session_id: None,
            active_session: None,
            timeline_list_state: ListState::new(0, ListAlignment::Top, px(600.)),
            summaries_expanded: false,
            expanded_keys: HashSet::new(),
            highlighted_message_uuid: None,
            subagent_stack: Vec::new(),
            memories_search_input,
            memories_query_text: String::new(),
            memories_show_archived: false,
            memories_project_filter: None,
            all_memories: Vec::new(),
            filtered_memories: Vec::new(),
            active_memories_count: 0,
            archived_memories_count: 0,
            selected_memory_id: None,
            metadata_never_index_present,
            pragmas: None,
            stats: StoreStats::default(),
            build_in_progress: false,
            last_build_result: None,
            _wal_watcher: None,
            _wal_task: None,
            wal_refresh_count: 0,
        };

        app.try_open_or_refresh_store(true);
        app.start_wal_watcher(cx);
        app
    }

    pub fn start_wal_watcher(&mut self, cx: &mut Context<Self>) {
        if self._wal_watcher.is_some() {
            return;
        }
        match watch_obelisk_wal(&self.db_path, Duration::from_millis(120)) {
            Ok((handle, rx)) => {
                let bridge = spawn_zero_idle_wal_bridge(rx);
                let task = cx.spawn(async move |this, cx| {
                    while let Some(_event) = NextWalEvent(Arc::clone(&bridge)).await {
                        if this
                            .update(cx, |app, cx| {
                                app.on_wal_event(cx);
                            })
                            .is_err()
                        {
                            break;
                        }
                    }
                });
                self._wal_watcher = Some(handle);
                self._wal_task = Some(task);
            }
            Err(_) => {
                // Data directory may not exist before first `obelisk --build`; retried after build/create.
            }
        }
    }

    fn on_wal_event(&mut self, cx: &mut Context<Self>) {
        self.wal_refresh_count += 1;
        self.try_open_or_refresh_store(false);
        cx.notify();
    }

    pub fn try_open_or_refresh_store(&mut self, select_first_session: bool) {
        self.metadata_never_index_present =
            metadata_never_index_path(&self.paths.data_dir).exists();

        if self.store.is_none() && self.db_path.exists() {
            match ObeliskReadStore::open_read_only(&self.db_path) {
                Ok(store) => {
                    self.store = Some(store);
                    self.last_error = None;
                }
                Err(err) => {
                    self.last_error = Some(err.to_string());
                }
            }
        } else if !self.db_path.exists() {
            self.store = None;
            self.pragmas = None;
            self.stats = StoreStats::default();
            self.sources.clear();
            self.projects.clear();
            self.catalogue_cache.clear();
            self.catalogue_total = 0;
            self.fts_hits.clear();
            self.active_session = None;
            self.selected_session_id = None;
            self.timeline_list_state.reset(0);
            self.subagent_stack.clear();
            self.all_memories.clear();
            self.filtered_memories.clear();
            return;
        }

        if let Some(store) = self.store.as_ref() {
            self.pragmas = store.pragma_diagnostics().ok();
            if let Ok(stats) = store.store_stats() {
                self.stats = stats;
            }
            if let Ok(sources) = store.list_sources() {
                self.sources = sources;
            }
            if let Ok(projects) = store.list_projects(&self.source_filter) {
                self.projects = projects;
            }
        }

        self.reload_catalogue_preserving_page(select_first_session);
        self.reload_fts_hits();
        self.reload_active_session_if_any();
        self.reload_memories();
    }

    pub fn build_catalogue_query(&self, page_idx: usize) -> CatalogueQuery {
        let trimmed = self.sessions_query_text.trim();
        CatalogueQuery {
            source: self.source_filter.clone(),
            project: self.project_filter.clone(),
            query: (!trimmed.is_empty()).then(|| trimmed.to_string()),
            quiet: self.quiet_mode,
            descending: true,
            offset: page_idx * CATALOGUE_PAGE_SIZE,
            limit: CATALOGUE_PAGE_SIZE,
        }
    }

    pub fn ensure_catalogue_page(&mut self, page_idx: usize) {
        self.last_visible_page = page_idx;
        if self.catalogue_cache.has_page(page_idx) {
            return;
        }
        let Some(store) = self.store.as_ref() else {
            return;
        };
        let query = self.build_catalogue_query(page_idx);
        match store.query_catalogue(&query) {
            Ok(page) => {
                self.catalogue_total = page.total;
                self.catalogue_cache.insert_page(page_idx, page.rows);
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
            }
        }
    }

    pub fn reload_catalogue_preserving_page(&mut self, select_first_if_none: bool) {
        self.catalogue_cache.clear();
        let Some(store) = self.store.as_ref() else {
            self.catalogue_total = 0;
            return;
        };
        let target_page = self.last_visible_page;
        let query = self.build_catalogue_query(target_page);
        match store.query_catalogue(&query) {
            Ok(page) => {
                self.catalogue_total = page.total;
                let first_id = page.rows.first().map(|s| s.id.clone());
                self.catalogue_cache.insert_page(target_page, page.rows);
                if target_page > 0 && self.catalogue_total <= target_page * CATALOGUE_PAGE_SIZE {
                    self.last_visible_page = 0;
                    self.ensure_catalogue_page(0);
                }
                if select_first_if_none
                    && self.selected_session_id.is_none()
                    && let Some(id) = first_id
                {
                    self.select_session(&id, true);
                }
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
            }
        }
    }

    pub fn reload_fts_hits(&mut self) {
        let trimmed = self.sessions_query_text.trim();
        if trimmed.is_empty() {
            self.fts_hits.clear();
            return;
        }
        let Some(store) = self.store.as_ref() else {
            self.fts_hits.clear();
            return;
        };
        let fts_query = FtsSearchQuery {
            query: trimmed.to_string(),
            source: self.source_filter.clone(),
            project: self.project_filter.clone(),
            session_id: None,
            include_meta: false,
            fallback_or: true,
            snippet_tokens: 24,
            limit: 60,
        };
        match store.search_messages_fts(&fts_query) {
            Ok(hits) => {
                self.fts_hits = hits;
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
                self.fts_hits.clear();
            }
        }
    }

    pub fn select_session(&mut self, session_id: &str, reset_scroll: bool) {
        let Some(store) = self.store.as_ref() else {
            return;
        };
        let is_new_session = self.selected_session_id.as_deref() != Some(session_id);
        match store.load_session_detail(session_id) {
            Ok(snapshot) => {
                let new_len = snapshot.items.len();
                let old_len = self.timeline_list_state.item_count();
                self.selected_session_id = Some(session_id.to_string());
                self.active_session = Some(snapshot);
                if is_new_session || reset_scroll {
                    self.subagent_stack.clear();
                    self.expanded_keys.clear();
                    self.summaries_expanded = false;
                    self.highlighted_message_uuid = None;
                    self.timeline_list_state.reset(new_len);
                } else if new_len != old_len {
                    self.timeline_list_state.splice(old_len.min(new_len)..old_len, new_len.saturating_sub(old_len.min(new_len)));
                }
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
            }
        }
    }

    fn reload_active_session_if_any(&mut self) {
        if let Some(session_id) = self.selected_session_id.clone() {
            self.select_session(&session_id, false);
        }
        if !self.subagent_stack.is_empty()
            && let Some(store) = self.store.as_ref()
        {
            for sub in &mut self.subagent_stack {
                if let Ok(items) = store.load_subagent_detail(&sub.agent_id) {
                    let old_len = sub.list_state.item_count();
                    let new_len = items.len();
                    sub.items = items;
                    if new_len != old_len {
                        sub.list_state.reset(new_len);
                    }
                }
            }
        }
    }

    pub fn open_session_and_reveal_message(
        &mut self,
        session_id: &str,
        target_uuid: Option<&str>,
        cx: &mut Context<Self>,
    ) {
        self.active_tab = ActiveTab::Sessions;
        self.subagent_stack.clear();
        let switching = self.selected_session_id.as_deref() != Some(session_id);
        self.select_session(session_id, switching);

        if let Some(uuid) = target_uuid.filter(|u| !u.is_empty()) {
            self.highlighted_message_uuid = Some(uuid.to_string());
            if let Some(snapshot) = self.active_session.as_ref() {
                let base_uuid = uuid.strip_suffix(":think").unwrap_or(uuid);
                if let Some(item_ix) = snapshot.items.iter().position(|item| {
                    item.anchor_uuid == uuid
                        || item.message_uuid == uuid
                        || item.message.uuid == uuid
                        || item.anchor_uuid == base_uuid
                        || item.message_uuid == base_uuid
                }) {
                    self.timeline_list_state.scroll_to_reveal_item(item_ix);
                }
            }
        }
        cx.notify();
    }

    pub fn drill_into_subagent(&mut self, subagent: &SubagentRef, cx: &mut Context<Self>) {
        let Some(store) = self.store.as_ref() else {
            return;
        };
        match store.load_subagent_detail(&subagent.agent_id) {
            Ok(items) => {
                let list_state = ListState::new(items.len(), ListAlignment::Top, px(600.));
                self.subagent_stack.push(SubagentViewState {
                    agent_id: subagent.agent_id.clone(),
                    agent_type: subagent.agent_type.clone(),
                    description: subagent.description.clone(),
                    duration_ms: subagent.duration_ms,
                    total_tokens: subagent.total_tokens,
                    items,
                    list_state,
                });
                cx.notify();
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
                cx.notify();
            }
        }
    }

    pub fn pop_subagent_drilldown(&mut self, cx: &mut Context<Self>) -> bool {
        if self.subagent_stack.pop().is_some() {
            cx.notify();
            true
        } else {
            false
        }
    }

    pub fn toggle_timeline_disclosure(&mut self, key: String, item_ix: usize, cx: &mut Context<Self>) {
        if !self.expanded_keys.remove(&key) {
            self.expanded_keys.insert(key);
        }
        if let Some(sub) = self.subagent_stack.last() {
            let count = sub.list_state.item_count();
            if item_ix < count {
                sub.list_state.splice(item_ix..item_ix + 1, 1);
            }
        } else {
            let count = self.timeline_list_state.item_count();
            if item_ix < count {
                self.timeline_list_state.splice(item_ix..item_ix + 1, 1);
            }
        }
        cx.notify();
    }

    pub fn on_sessions_query_changed(&mut self, text: String, cx: &mut Context<Self>) {
        if self.sessions_query_text == text {
            return;
        }
        self.sessions_query_text = text;
        self.last_visible_page = 0;
        self.reload_catalogue_preserving_page(false);
        self.reload_fts_hits();
        cx.notify();
    }

    pub fn set_source_filter(&mut self, filter: SourceFilter, cx: &mut Context<Self>) {
        if self.source_filter == filter {
            return;
        }
        self.source_filter = filter;
        self.project_filter = None;
        self.last_visible_page = 0;
        if let Some(store) = self.store.as_ref()
            && let Ok(projects) = store.list_projects(&self.source_filter)
        {
            self.projects = projects;
        }
        self.reload_catalogue_preserving_page(false);
        self.reload_fts_hits();
        cx.notify();
    }

    pub fn set_project_filter(&mut self, project: Option<String>, cx: &mut Context<Self>) {
        if self.project_filter == project {
            return;
        }
        self.project_filter = project;
        self.last_visible_page = 0;
        self.reload_catalogue_preserving_page(false);
        self.reload_fts_hits();
        cx.notify();
    }

    pub fn set_quiet_mode(&mut self, quiet: bool, cx: &mut Context<Self>) {
        if self.quiet_mode == quiet {
            return;
        }
        self.quiet_mode = quiet;
        self.last_visible_page = 0;
        self.reload_catalogue_preserving_page(false);
        cx.notify();
    }

    pub fn reload_memories(&mut self) {
        let Some(store) = self.store.as_ref() else {
            self.all_memories.clear();
            self.filtered_memories.clear();
            self.active_memories_count = 0;
            self.archived_memories_count = 0;
            return;
        };

        let all_with_archived = store.list_memories(true).unwrap_or_default();
        self.active_memories_count = all_with_archived.iter().filter(|m| !m.is_archived()).count();
        self.archived_memories_count = all_with_archived.iter().filter(|m| m.is_archived()).count();

        let query = self.memories_query_text.trim();
        let base_records = if query.is_empty() {
            all_with_archived
        } else {
            store.search_memories(query, true).unwrap_or_default()
        };
        self.all_memories = base_records;
        self.recompute_filtered_memories();
    }

    pub fn recompute_filtered_memories(&mut self) {
        self.filtered_memories = self
            .all_memories
            .iter()
            .filter(|m| m.is_archived() == self.memories_show_archived)
            .filter(|m| {
                self.memories_project_filter
                    .as_deref()
                    .is_none_or(|proj| m.project.as_deref() == Some(proj))
            })
            .cloned()
            .collect();

        let still_exists = self
            .selected_memory_id
            .as_deref()
            .is_some_and(|sel| self.filtered_memories.iter().any(|m| m.id == sel));
        if !still_exists {
            self.selected_memory_id = self.filtered_memories.first().map(|m| m.id.clone());
        }
    }

    pub fn on_memories_query_changed(&mut self, text: String, cx: &mut Context<Self>) {
        if self.memories_query_text == text {
            return;
        }
        self.memories_query_text = text;
        self.reload_memories();
        cx.notify();
    }

    pub fn reveal_filesystem_path(&mut self, target: PathBuf, cx: &mut Context<Self>) {
        match reveal_path(&target) {
            Ok(()) => {
                self.status_notice = Some(format!("Revealed {}", target.display()));
                self.last_error = None;
            }
            Err(err) => {
                self.last_error = Some(format!("Reveal failed for {}: {err}", target.display()));
            }
        }
        cx.notify();
    }

    pub fn create_metadata_never_index(&mut self, cx: &mut Context<Self>) {
        match ensure_metadata_never_index(&self.paths.data_dir) {
            Ok(marker) => {
                self.metadata_never_index_present = marker.exists();
                self.status_notice = Some(format!(
                    "Spotlight exclusion active at {}",
                    marker.display()
                ));
                self.last_error = None;
                self.start_wal_watcher(cx);
            }
            Err(err) => {
                self.last_error = Some(err.to_string());
            }
        }
        cx.notify();
    }

    pub fn run_obelisk_build_async(&mut self, cx: &mut Context<Self>) {
        if self.build_in_progress {
            return;
        }
        self.build_in_progress = true;
        self.status_notice = Some("Running `obelisk --build` in background…".to_string());
        self.last_error = None;
        cx.notify();

        let paths = self.paths.clone();
        let bg_job = cx
            .background_executor()
            .spawn(async move { trigger_obelisk_build(&paths) });

        cx.spawn(async move |this, cx| {
            let result = bg_job.await;
            let _ = this.update(cx, |app, cx| {
                app.build_in_progress = false;
                if result.succeeded {
                    app.status_notice = Some(format!(
                        "`{}` completed in {}ms",
                        result.command, result.duration_ms
                    ));
                    app.last_error = None;
                } else {
                    app.last_error = Some(format!(
                        "`{}` exited with {:?}: {}",
                        result.command,
                        result.exit_code,
                        result.stderr.lines().next().unwrap_or("build failed")
                    ));
                }
                app.last_build_result = Some(result);
                app.try_open_or_refresh_store(true);
                app.start_wal_watcher(cx);
                cx.notify();
            });
        })
        .detach();
    }

    fn handle_view_sessions(&mut self, _: &ViewSessions, _window: &mut Window, cx: &mut Context<Self>) {
        self.active_tab = ActiveTab::Sessions;
        cx.notify();
    }

    fn handle_view_memories(&mut self, _: &ViewMemories, _window: &mut Window, cx: &mut Context<Self>) {
        self.active_tab = ActiveTab::Memories;
        cx.notify();
    }

    fn handle_view_settings(&mut self, _: &ViewSettings, _window: &mut Window, cx: &mut Context<Self>) {
        self.active_tab = ActiveTab::Settings;
        cx.notify();
    }

    fn handle_focus_search(&mut self, _: &FocusSearch, window: &mut Window, cx: &mut Context<Self>) {
        match self.active_tab {
            ActiveTab::Sessions => {
                self.sessions_search_input
                    .update(cx, |input, cx| input.focus(window, cx));
            }
            ActiveTab::Memories => {
                self.memories_search_input
                    .update(cx, |input, cx| input.focus(window, cx));
            }
            ActiveTab::Settings => {
                self.active_tab = ActiveTab::Sessions;
                self.sessions_search_input
                    .update(cx, |input, cx| input.focus(window, cx));
                cx.notify();
            }
        }
    }

    fn handle_escape_back(&mut self, _: &EscapeBack, window: &mut Window, cx: &mut Context<Self>) {
        if self.sessions_search_input.read(cx).is_focused(window) {
            if !self.sessions_search_input.read(cx).text().is_empty() {
                self.sessions_search_input
                    .update(cx, |input, cx| input.clear(window, cx));
            } else {
                window.focus(&self.focus_handle, cx);
            }
            return;
        }
        if self.memories_search_input.read(cx).is_focused(window) {
            if !self.memories_search_input.read(cx).text().is_empty() {
                self.memories_search_input
                    .update(cx, |input, cx| input.clear(window, cx));
            } else {
                window.focus(&self.focus_handle, cx);
            }
            return;
        }
        if self.active_tab == ActiveTab::Sessions && self.pop_subagent_drilldown(cx) {
            return;
        }
        window.focus(&self.focus_handle, cx);
    }

    fn handle_refresh_store(&mut self, _: &RefreshStore, _window: &mut Window, cx: &mut Context<Self>) {
        self.try_open_or_refresh_store(false);
        self.status_notice = Some("Refreshed read-only SQLite WAL snapshot".to_string());
        cx.notify();
    }

    fn handle_close_window(&mut self, _: &CloseWindow, window: &mut Window, _cx: &mut Context<Self>) {
        window.remove_window();
    }

    fn handle_quit_app(&mut self, _: &QuitApp, _window: &mut Window, cx: &mut Context<Self>) {
        cx.quit();
    }

    fn render_top_chrome(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let active_tab = self.active_tab;
        let db_online = self.store.is_some();
        let total_sessions = self.stats.total_sessions;
        let active_memories = self.stats.active_memories;
        let layout_label = self.paths.layout.as_str().to_uppercase();
        let wal_events = self.wal_refresh_count;

        // Leave 78px left gutter on macOS for native traffic lights in transparent titlebar
        #[cfg(target_os = "macos")]
        let left_pad = px(82.);
        #[cfg(not(target_os = "macos"))]
        let left_pad = px(14.);

        div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .w_full()
            .h(px(40.))
            .pl(left_pad)
            .pr_3()
            .bg(rgb(BG_PANEL))
            .border_b_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_3()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .w(px(7.))
                                    .h(px(15.))
                                    .rounded_xs()
                                    .bg(rgb(ACCENT)),
                            )
                            .child(
                                div()
                                    .text_size(px(13.5))
                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                                    .child("Obelisk"),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1()
                            .p(px(2.))
                            .rounded_md()
                            .bg(rgb(BG_APP))
                            .border_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .children(
                                [ActiveTab::Sessions, ActiveTab::Memories, ActiveTab::Settings]
                                    .into_iter()
                                    .map(|tab| {
                                        let is_active = tab == active_tab;
                                        let badge = match tab {
                                            ActiveTab::Sessions => Some(total_sessions.to_string()),
                                            ActiveTab::Memories => {
                                                Some(active_memories.to_string())
                                            }
                                            ActiveTab::Settings => None,
                                        };
                                        let tab_id =
                                            ElementId::Name(format!("nav-tab-{}", tab.label()).into());
                                        div()
                                            .id(tab_id)
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1p5()
                                            .px_2p5()
                                            .py(px(3.))
                                            .rounded_sm()
                                            .cursor_pointer()
                                            .bg(if is_active {
                                                rgb(ACCENT_SOFT_BG)
                                            } else {
                                                rgb(BG_APP)
                                            })
                                            .when(!is_active, |el| {
                                                el.hover(|s| s.bg(rgb(BG_HOVER)))
                                            })
                                            .on_click(cx.listener(move |this, _, _, cx| {
                                                this.active_tab = tab;
                                                cx.notify();
                                            }))
                                            .child(
                                                div()
                                                    .text_size(px(12.))
                                                    .font_weight(if is_active {
                                                        gpui::FontWeight::SEMIBOLD
                                                    } else {
                                                        gpui::FontWeight::NORMAL
                                                    })
                                                    .text_color(if is_active {
                                                        rgb(FG_PRIMARY)
                                                    } else {
                                                        rgb(FG_MUTED)
                                                    })
                                                    .child(tab.label()),
                                            )
                                            .when_some(badge, |el, count| {
                                                el.child(
                                                    div()
                                                        .px_1p5()
                                                        .rounded_sm()
                                                        .bg(rgb(BG_CARD))
                                                        .text_size(px(10.5))
                                                        .text_color(if is_active {
                                                            rgb(ACCENT)
                                                        } else {
                                                            rgb(FG_SUBTLE)
                                                        })
                                                        .child(count),
                                                )
                                            })
                                            .child(
                                                div()
                                                    .text_size(px(10.))
                                                    .text_color(rgb(FG_SUBTLE))
                                                    .child(tab.shortcut_hint()),
                                            )
                                    }),
                            ),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_2()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .px_2()
                            .py(px(2.))
                            .rounded_sm()
                            .bg(rgb(BG_CARD))
                            .border_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .child(div().w(px(6.)).h(px(6.)).rounded_full().bg(if db_online {
                                rgb(0x4ade80)
                            } else {
                                rgb(WARNING_FG)
                            }))
                            .child(
                                div()
                                    .text_size(px(11.))
                                    .text_color(rgb(FG_MUTED))
                                    .child(if db_online {
                                        if wal_events > 0 {
                                            format!("WAL RO · {layout_label} · {wal_events} live")
                                        } else {
                                            format!("WAL RO · {layout_label}")
                                        }
                                    } else {
                                        format!("Unindexed · {layout_label}")
                                    }),
                            ),
                    )
                    .child(
                        div()
                            .id("top-refresh-btn")
                            .px_2()
                            .py(px(2.))
                            .rounded_sm()
                            .cursor_pointer()
                            .bg(rgb(BG_CARD))
                            .border_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .hover(|s| s.bg(rgb(BG_HOVER)))
                            .text_size(px(11.))
                            .text_color(rgb(FG_MUTED))
                            .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.try_open_or_refresh_store(false);
                                cx.notify();
                            }))
                            .child("↻ ⌘R"),
                    ),
            )
    }

    fn render_banners(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let legacy = self.legacy_warning.clone();
        let err = self.last_error.clone();
        let has_any = legacy.is_some() || err.is_some();

        div()
            .when(has_any, |el| {
                el.flex()
                    .flex_col()
                    .w_full()
                    .when_some(legacy, |el, msg| {
                        el.child(
                            div()
                                .flex()
                                .flex_row()
                                .items_center()
                                .justify_between()
                                .px_3()
                                .py_1()
                                .bg(rgb(WARNING_BG))
                                .border_b_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .text_size(px(11.5))
                                .text_color(rgb(WARNING_FG))
                                .child(msg),
                        )
                    })
                    .when_some(err, |el, msg| {
                        el.child(
                            div()
                                .flex()
                                .flex_row()
                                .items_center()
                                .justify_between()
                                .px_3()
                                .py_1()
                                .bg(rgb(0x2d1219))
                                .border_b_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .text_size(px(11.5))
                                .text_color(rgb(0xf87171))
                                .child(msg)
                                .child(
                                    div()
                                        .id("dismiss-error-banner")
                                        .px_2()
                                        .cursor_pointer()
                                        .text_color(rgb(FG_PRIMARY))
                                        .on_click(cx.listener(|this, _, _, cx| {
                                            this.last_error = None;
                                            cx.notify();
                                        }))
                                        .child("Dismiss"),
                                ),
                        )
                    })
            })
    }

    fn render_main_split(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .flex()
            .flex_row()
            .flex_1()
            .w_full()
            .overflow_hidden()
            .child(self.render_sessions_sidebar(cx))
            .child(self.render_timeline_pane(cx))
    }
}

impl Render for AppView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let body = match self.active_tab {
            ActiveTab::Sessions => self.render_main_split(cx).into_any_element(),
            ActiveTab::Memories => self.render_memories_tab(cx).into_any_element(),
            ActiveTab::Settings => self.render_settings_tab(cx).into_any_element(),
        };

        div()
            .flex()
            .flex_col()
            .size_full()
            .bg(rgb(BG_APP))
            .text_color(rgb(FG_PRIMARY))
            .track_focus(&self.focus_handle)
            .on_action(cx.listener(Self::handle_view_sessions))
            .on_action(cx.listener(Self::handle_view_memories))
            .on_action(cx.listener(Self::handle_view_settings))
            .on_action(cx.listener(Self::handle_focus_search))
            .on_action(cx.listener(Self::handle_escape_back))
            .on_action(cx.listener(Self::handle_refresh_store))
            .on_action(cx.listener(Self::handle_close_window))
            .on_action(cx.listener(Self::handle_quit_app))
            .child(self.render_top_chrome(cx))
            .child(self.render_banners(cx))
            .child(body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dummy_session(id: usize) -> SessionSummary {
        SessionSummary {
            id: format!("sess-{id}"),
            title: Some(format!("Session {id}")),
            project: Some("obelisk".to_string()),
            project_path: None,
            started_at: Some("2026-12-17T10:00:00Z".to_string()),
            ended_at: None,
            git_branch: Some("main".to_string()),
            version: None,
            message_count: 12,
            jsonl_path: None,
            source: "claude".to_string(),
        }
    }

    #[test]
    fn catalogue_lru_cache_enforces_eight_page_eight_hundred_item_bound() {
        let mut cache = CatalogueLruCache::new();
        for page in 0..12 {
            let rows: Vec<SessionSummary> = (0..CATALOGUE_PAGE_SIZE)
                .map(|i| dummy_session(page * CATALOGUE_PAGE_SIZE + i))
                .collect();
            cache.insert_page(page, rows);
            assert!(cache.cached_page_count() <= MAX_CACHED_CATALOGUE_PAGES);
            assert!(cache.resident_row_count() <= MAX_CACHED_CATALOGUE_PAGES * CATALOGUE_PAGE_SIZE);
        }

        assert_eq!(cache.cached_page_count(), 8);
        assert_eq!(cache.resident_row_count(), 800);
        assert!(!cache.has_page(0));
        assert!(cache.has_page(4));

        // Touch page 4 so it becomes MRU, then insert page 12: page 5 must be evicted instead of 4.
        assert_eq!(cache.get_row(4 * CATALOGUE_PAGE_SIZE).unwrap().id, "sess-400");
        cache.insert_page(12, vec![dummy_session(1200)]);
        assert!(cache.has_page(4));
        assert!(!cache.has_page(5));
    }
}
