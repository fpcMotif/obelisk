// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::time::Duration;

use coffee::{Cx, channel};
use obelisk_store::{
    BuildTriggerResult, CatalogueQuery, FtsMessageHit, FtsSearchQuery, MemoryRecord, ObeliskPaths,
    ObeliskReadStore, ObeliskStorageLayout, PragmaDiagnostics, ProjectFacet, SessionDetailSnapshot,
    SessionSummary, SourceFilter, SourceStat, StorageEngine, StoreError, StoreStats, SubagentRef,
    TimelineItem, WalWatcherHandle, ensure_metadata_never_index, metadata_never_index_path,
    reveal_path, trigger_obelisk_build, warn_legacy_storage_ignored, watch_obelisk_wal,
};

pub const PAGE: usize = 100;
pub const MAX_PAGES: usize = 8;
const DEBOUNCE: Duration = Duration::from_millis(120);
const DEFAULT_ROW_HEIGHT: f32 = 64.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tab {
    Sessions,
    Memories,
    Settings,
}

impl Tab {
    pub const ALL: [(Tab, &'static str, &'static str); 3] = [
        (Tab::Sessions, "tab-sessions", "Sessions"),
        (Tab::Memories, "tab-memories", "Memories"),
        (Tab::Settings, "tab-settings", "Settings"),
    ];
}

pub struct SubagentViewState {
    pub agent_id: String,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub items: Vec<TimelineItem>,
    pub heights: Vec<f32>,
    pub heights_dirty: bool,
}

pub struct Viewer {
    pub paths: ObeliskPaths,
    pub db_path: PathBuf,
    pub legacy_warning: Option<String>,
    pub error: Option<String>,
    pub status_notice: Option<String>,
    pub tab: Tab,
    pub query: String,
    pub quiet: bool,
    pub source_filter: SourceFilter,
    pub project_filter: Option<String>,
    pub sources: Vec<SourceStat>,
    pub projects: Vec<ProjectFacet>,
    pub stats: StoreStats,
    pub total: usize,
    pub fts_hits: Vec<FtsMessageHit>,
    pub fts_panel_collapsed: bool,
    pub selected: Option<String>,
    pub detail: Option<SessionDetailSnapshot>,
    pub expanded_keys: HashSet<String>,
    pub summaries_expanded: bool,
    pub highlighted_message_uuid: Option<String>,
    pub subagent_stack: Vec<SubagentViewState>,
    pub timeline_heights: Vec<f32>,
    pub timeline_width: f32,
    pub timeline_heights_dirty: bool,
    pub pending_scroll_to_item: Option<usize>,
    pub pending_scroll_y: Option<f32>,
    pub last_timeline_scroll_y: f32,
    pub memories_query: String,
    pub memories_show_archived: bool,
    pub memories_project_filter: Option<String>,
    pub all_memories: Vec<MemoryRecord>,
    pub filtered_memories: Vec<MemoryRecord>,
    pub active_memories_count: usize,
    pub archived_memories_count: usize,
    pub selected_memory_id: Option<String>,
    pub pragmas: Option<PragmaDiagnostics>,
    pub metadata_never_index_present: bool,
    pub build_in_progress: bool,
    pub last_build_result: Option<BuildTriggerResult>,
    pub refreshes: u64,
    pending_anchor: Option<(String, f32, f32)>,
    pages: VecDeque<(usize, Vec<SessionSummary>)>,
    store: Option<ObeliskReadStore>,
    watcher: Option<WalWatcherHandle>,
}

/// Splits an FTS5 snippet containing `«` and `»` markers into `(segment, is_highlighted)` pairs.
pub fn parse_fts_snippet_segments(snippet: &str) -> Vec<(String, bool)> {
    let mut out = Vec::new();
    let cleaned = snippet.replace(['\n', '\r', '\t'], " ");
    let mut rest = cleaned.as_str();
    while let Some(open_idx) = rest.find('«') {
        let before = &rest[..open_idx];
        if !before.is_empty() {
            out.push((before.to_owned(), false));
        }
        let after_open = &rest[open_idx + '«'.len_utf8()..];
        if let Some(close_idx) = after_open.find('»') {
            let matched = &after_open[..close_idx];
            if !matched.is_empty() {
                out.push((matched.to_owned(), true));
            }
            rest = &after_open[close_idx + '»'.len_utf8()..];
        } else {
            out.push((after_open.to_owned(), true));
            rest = "";
            break;
        }
    }
    if !rest.is_empty() {
        out.push((rest.to_owned(), false));
    }
    if out.is_empty() {
        out.push((cleaned, false));
    }
    out
}

fn compute_scroll_anchor(
    items: &[TimelineItem],
    heights: &[f32],
    scroll_y: f32,
) -> Option<(String, f32, f32)> {
    if scroll_y <= 0.0 || items.is_empty() || heights.len() != items.len() {
        return None;
    }
    let mut y = 0.0_f32;
    for (item, &h) in items.iter().zip(heights.iter()) {
        let next_y = y + h;
        if next_y > scroll_y {
            return Some((item.key.clone(), (scroll_y - y).max(0.0), y));
        }
        y = next_y;
    }
    items.last().zip(heights.last()).map(|(item, &h)| {
        let last_y = (y - h).max(0.0);
        (item.key.clone(), (scroll_y - last_y).max(0.0), last_y)
    })
}

impl Viewer {
    pub fn with_paths(paths: ObeliskPaths, db_override: Option<PathBuf>) -> Viewer {
        let db_path = db_override.unwrap_or_else(|| paths.db_path.clone());
        let legacy_warning = warn_legacy_storage_ignored(&paths, |p| p.exists());
        let metadata_never_index_present = metadata_never_index_path(&paths.data_dir).exists();
        Viewer {
            paths,
            db_path,
            legacy_warning,
            error: None,
            status_notice: None,
            tab: Tab::Sessions,
            query: String::new(),
            quiet: false,
            source_filter: SourceFilter::All,
            project_filter: None,
            sources: Vec::new(),
            projects: Vec::new(),
            stats: StoreStats::default(),
            total: 0,
            fts_hits: Vec::new(),
            fts_panel_collapsed: false,
            selected: None,
            detail: None,
            expanded_keys: HashSet::new(),
            summaries_expanded: false,
            highlighted_message_uuid: None,
            subagent_stack: Vec::new(),
            timeline_heights: Vec::new(),
            timeline_width: 0.0,
            timeline_heights_dirty: false,
            pending_scroll_to_item: None,
            pending_scroll_y: None,
            last_timeline_scroll_y: 0.0,
            memories_query: String::new(),
            memories_show_archived: false,
            memories_project_filter: None,
            all_memories: Vec::new(),
            filtered_memories: Vec::new(),
            active_memories_count: 0,
            archived_memories_count: 0,
            selected_memory_id: None,
            pragmas: None,
            metadata_never_index_present,
            build_in_progress: false,
            last_build_result: None,
            refreshes: 0,
            pending_anchor: None,
            pages: VecDeque::new(),
            store: None,
            watcher: None,
        }
    }

    pub fn new(db_path: PathBuf) -> Viewer {
        // Root synthetic paths next to `db_path` so tests never inspect real `$HOME`.
        let data_dir = db_path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        let paths = ObeliskPaths {
            layout: ObeliskStorageLayout::Custom,
            config_dir: data_dir.clone(),
            settings_path: data_dir.join("settings.json"),
            writer_lock_path: data_dir.join("writer.lock.sqlite"),
            recap_dir: data_dir.join("recap"),
            legacy_dir: data_dir.join(".obelisk"),
            legacy_db_path: data_dir.join(".claude").join("obelisk.sqlite"),
            db_path: db_path.clone(),
            data_dir,
        };
        Self::with_paths(paths, Some(db_path))
    }

    pub fn has_store(&self) -> bool {
        self.store.is_some()
    }

    pub fn refresh_legacy_warning(&mut self) {
        self.legacy_warning = warn_legacy_storage_ignored(&self.paths, |p| p.exists());
    }

    pub fn watch(&mut self, cx: &mut Cx) {
        if self.watcher.is_some() {
            return;
        }
        let Ok((handle, events)) = watch_obelisk_wal(&self.db_path, DEBOUNCE) else {
            return;
        };
        let (tx, rx) = channel::<()>();
        std::thread::spawn(move || {
            while events.recv().is_ok() {
                if tx.is_closed() {
                    return;
                }
                tx.send(());
            }
        });
        let entity = cx.entity::<Viewer>();
        cx.on_message(&entity, rx, |viewer: &mut Viewer, (), cx| {
            viewer.last_timeline_scroll_y = cx.scroll_offset("timeline").y.max(0.0);
            viewer.refreshes += 1;
            viewer.refresh();
        });
        self.watcher = Some(handle);
    }

    pub fn refresh(&mut self) {
        if let Err(error) = self.try_refresh() {
            self.error = Some(error.to_string());
        }
    }

    fn try_refresh(&mut self) -> Result<(), StoreError> {
        self.pages.clear();
        self.metadata_never_index_present =
            metadata_never_index_path(&self.paths.data_dir).exists();
        self.refresh_legacy_warning();
        if !self.db_path.exists() {
            self.store = None;
            self.stats = StoreStats::default();
            self.total = 0;
            self.selected = None;
            self.detail = None;
            self.sources.clear();
            self.projects.clear();
            self.fts_hits.clear();
            self.all_memories.clear();
            self.filtered_memories.clear();
            self.active_memories_count = 0;
            self.archived_memories_count = 0;
            self.selected_memory_id = None;
            self.pragmas = None;
            self.expanded_keys.clear();
            self.summaries_expanded = false;
            self.highlighted_message_uuid = None;
            self.subagent_stack.clear();
            self.timeline_heights.clear();
            self.timeline_heights_dirty = false;
            self.pending_scroll_to_item = None;
            self.pending_scroll_y = None;
            self.last_timeline_scroll_y = 0.0;
            self.pending_anchor = None;
            self.error = None;
            return Ok(());
        }
        let needs_reopen = self
            .store
            .as_ref()
            .is_none_or(|store| store.db_path() != self.db_path.as_path());
        if needs_reopen {
            self.store = Some(ObeliskReadStore::open_read_only(&self.db_path)?);
        }
        if let Some(store) = &self.store {
            self.stats = store.store_stats()?;
            self.pragmas = store.pragma_diagnostics().ok();
            self.sources = store.list_sources()?;
            self.projects = store.list_projects(&self.source_filter)?;
        }
        self.error = None;
        self.load_page(0)?;
        self.reload_fts_hits();
        self.reload_active_session_preserving_anchor();
        self.reload_memories();
        Ok(())
    }

    fn load_page(&mut self, page: usize) -> Result<(), StoreError> {
        let Some(store) = &self.store else {
            return Ok(());
        };
        if self.pages.iter().any(|(held, _)| *held == page) {
            return Ok(());
        }
        let query = self.query.trim();
        let found = store.query_catalogue(&CatalogueQuery {
            source: self.source_filter.clone(),
            project: self.project_filter.clone(),
            query: (!query.is_empty()).then(|| query.to_owned()),
            quiet: self.quiet,
            descending: true,
            offset: page * PAGE,
            limit: PAGE,
        })?;
        self.total = found.total;
        self.pages.push_front((page, found.rows));
        self.pages.truncate(MAX_PAGES);
        Ok(())
    }

    fn reload_catalogue_and_fts(&mut self) {
        self.pages.clear();
        if self.store.is_none() {
            self.total = 0;
            self.fts_hits.clear();
            return;
        }
        self.error = None;
        if let Err(error) = self.load_page(0) {
            self.error = Some(error.to_string());
        }
        self.reload_fts_hits();
    }

    pub fn show_rows(&mut self, first: usize, last: usize) {
        for page in first / PAGE..=last.min(self.total.saturating_sub(1)) / PAGE {
            if let Err(error) = self.load_page(page) {
                self.error = Some(error.to_string());
            }
        }
    }

    pub fn session(&self, row: usize) -> Option<&SessionSummary> {
        let (_, rows) = self.pages.iter().find(|(page, _)| *page == row / PAGE)?;
        rows.get(row % PAGE)
    }

    pub fn held_rows(&self) -> usize {
        self.pages.iter().map(|(_, rows)| rows.len()).sum()
    }

    pub fn find(&mut self, query: &str) {
        if self.query == query {
            return;
        }
        self.query = query.to_owned();
        self.reload_catalogue_and_fts();
    }

    pub fn set_quiet(&mut self, quiet: bool) {
        if self.quiet == quiet {
            return;
        }
        self.quiet = quiet;
        self.pages.clear();
        if self.store.is_none() {
            self.total = 0;
            return;
        }
        self.error = None;
        if let Err(error) = self.load_page(0) {
            self.error = Some(error.to_string());
        }
    }

    pub fn set_source_filter(&mut self, filter: SourceFilter) {
        if self.source_filter == filter {
            return;
        }
        self.source_filter = filter;
        self.project_filter = None;
        self.pages.clear();
        if self.store.is_none() {
            self.projects.clear();
            self.total = 0;
            self.fts_hits.clear();
            return;
        }
        self.error = None;
        if let Some(store) = &self.store {
            match store.list_projects(&self.source_filter) {
                Ok(projects) => self.projects = projects,
                Err(error) => self.error = Some(error.to_string()),
            }
        }
        if let Err(error) = self.load_page(0) {
            self.error = Some(error.to_string());
        }
        self.reload_fts_hits();
    }

    pub fn set_project_filter(&mut self, project: Option<String>) {
        if self.project_filter == project {
            return;
        }
        self.project_filter = project;
        self.reload_catalogue_and_fts();
    }

    pub fn reload_fts_hits(&mut self) {
        let trimmed = self.query.trim();
        if trimmed.is_empty() {
            self.fts_hits.clear();
            return;
        }
        let Some(store) = &self.store else {
            self.fts_hits.clear();
            return;
        };
        let fts_query = FtsSearchQuery {
            query: trimmed.to_owned(),
            source: self.source_filter.clone(),
            project: self.project_filter.clone(),
            session_id: None,
            include_meta: false,
            fallback_or: true,
            snippet_tokens: 24,
            limit: 60,
        };
        match store.search_messages_fts(&fts_query) {
            Ok(hits) => self.fts_hits = hits,
            Err(error) => {
                self.error = Some(error.to_string());
                self.fts_hits.clear();
            }
        }
    }

    fn reset_session_view_state(&mut self) {
        self.subagent_stack.clear();
        self.expanded_keys.clear();
        self.summaries_expanded = false;
        self.highlighted_message_uuid = None;
        self.timeline_heights.clear();
        self.timeline_heights_dirty = true;
        self.pending_scroll_to_item = None;
        self.pending_scroll_y = Some(0.0);
        self.last_timeline_scroll_y = 0.0;
        self.pending_anchor = None;
    }

    pub fn select(&mut self, id: &str) {
        let is_new_session = self.selected.as_deref() != Some(id);
        self.selected = Some(id.to_owned());
        let Some(store) = &self.store else {
            if is_new_session {
                self.detail = None;
                self.reset_session_view_state();
            }
            return;
        };
        match store.load_session_detail(id) {
            Ok(detail) => {
                self.detail = Some(detail);
                self.timeline_heights_dirty = true;
                if is_new_session {
                    self.reset_session_view_state();
                }
            }
            Err(error) => self.error = Some(error.to_string()),
        }
    }

    pub fn open_session_and_reveal_message(&mut self, session_id: &str, target_uuid: Option<&str>) {
        self.tab = Tab::Sessions;
        self.subagent_stack.clear();
        let switching = self.selected.as_deref() != Some(session_id);
        if switching || self.detail.is_none() {
            self.select(session_id);
        }
        self.pending_scroll_to_item = None;
        if let Some(uuid) = target_uuid.filter(|u| !u.is_empty()) {
            self.highlighted_message_uuid = Some(uuid.to_owned());
            if let Some(snapshot) = &self.detail {
                let base_uuid = uuid.strip_suffix(":think").unwrap_or(uuid);
                if let Some(item_ix) = snapshot.items.iter().position(|item| {
                    item.anchor_uuid == uuid
                        || item.message_uuid == uuid
                        || item.message.uuid == uuid
                        || item.anchor_uuid == base_uuid
                        || item.message_uuid == base_uuid
                }) {
                    self.pending_scroll_to_item = Some(item_ix);
                    self.pending_scroll_y = None;
                }
            }
        }
    }

    pub fn reload_active_session_preserving_anchor(&mut self) {
        if self.store.is_none() {
            return;
        }
        let anchor = compute_scroll_anchor(
            self.active_items(),
            self.active_heights(),
            self.last_timeline_scroll_y,
        );
        let mut reloaded = false;
        let mut first_error: Option<String> = None;
        if let Some(store) = self.store.as_ref() {
            if let Some(session_id) = self.selected.as_deref() {
                match store.load_session_detail(session_id) {
                    Ok(detail) => {
                        self.detail = Some(detail);
                        self.timeline_heights_dirty = true;
                        reloaded = true;
                    }
                    Err(error) => first_error = Some(error.to_string()),
                }
            }
            for sub in &mut self.subagent_stack {
                match store.load_subagent_detail(&sub.agent_id) {
                    Ok(items) => {
                        sub.items = items;
                        sub.heights_dirty = true;
                        reloaded = true;
                    }
                    Err(error) => {
                        if first_error.is_none() {
                            first_error = Some(error.to_string());
                        }
                    }
                }
            }
        }
        if let Some(error) = first_error {
            self.error = Some(error);
        }
        if !reloaded {
            return;
        }
        if let Some((anchor_key, intra_offset, old_y)) = anchor {
            if self.timeline_width > 0.0 {
                self.ensure_timeline_heights(self.timeline_width);
                self.apply_scroll_anchor(&anchor_key, intra_offset, old_y);
            } else {
                self.pending_anchor = Some((anchor_key, intra_offset, old_y));
            }
        } else if self.timeline_width > 0.0 {
            self.ensure_timeline_heights(self.timeline_width);
        }
    }

    fn apply_scroll_anchor(&mut self, anchor_key: &str, intra_offset: f32, old_y: f32) {
        let items = self.active_items();
        let heights = self.active_heights();
        if heights.len() != items.len() {
            return;
        }
        if let Some(pos) = items.iter().position(|item| item.key == anchor_key) {
            let new_y: f32 = heights[..pos].iter().sum();
            if (new_y - old_y).abs() > 0.5 {
                let target = (new_y + intra_offset).max(0.0);
                self.pending_scroll_y = Some(target);
                self.last_timeline_scroll_y = target;
            }
        }
    }

    pub fn ensure_timeline_heights(&mut self, pane_w: f32) {
        if pane_w <= 0.0 {
            return;
        }
        if (pane_w - self.timeline_width).abs() > 1.0 {
            self.timeline_width = pane_w;
            self.timeline_heights_dirty = true;
            for sub in &mut self.subagent_stack {
                sub.heights_dirty = true;
            }
        }
        if let Some(sub) = self.subagent_stack.last_mut() {
            if sub.heights_dirty || sub.heights.len() != sub.items.len() {
                sub.heights = sub
                    .items
                    .iter()
                    .map(|item| {
                        crate::timeline_view::measure_timeline_item(
                            item,
                            &self.expanded_keys,
                            pane_w,
                        )
                    })
                    .collect();
                sub.heights_dirty = false;
            }
        } else if let Some(detail) = &self.detail {
            if self.timeline_heights_dirty || self.timeline_heights.len() != detail.items.len() {
                self.timeline_heights = detail
                    .items
                    .iter()
                    .map(|item| {
                        crate::timeline_view::measure_timeline_item(
                            item,
                            &self.expanded_keys,
                            pane_w,
                        )
                    })
                    .collect();
                self.timeline_heights_dirty = false;
            }
        } else {
            self.timeline_heights.clear();
            self.timeline_heights_dirty = false;
        }
        if let Some((anchor_key, intra_offset, old_y)) = self.pending_anchor.take() {
            self.apply_scroll_anchor(&anchor_key, intra_offset, old_y);
        }
    }

    fn active_heights(&self) -> &[f32] {
        if let Some(sub) = self.subagent_stack.last() {
            &sub.heights
        } else {
            &self.timeline_heights
        }
    }

    pub fn timeline_row_height(&self, i: usize) -> f32 {
        self.active_heights()
            .get(i)
            .copied()
            .unwrap_or(DEFAULT_ROW_HEIGHT)
    }

    pub fn active_items(&self) -> &[TimelineItem] {
        if let Some(sub) = self.subagent_stack.last() {
            &sub.items
        } else if let Some(detail) = &self.detail {
            &detail.items
        } else {
            &[]
        }
    }

    pub fn toggle_disclosure(&mut self, key: String, item_ix: usize) {
        if !self.expanded_keys.remove(&key) {
            self.expanded_keys.insert(key);
        }
        if self.timeline_width <= 0.0 {
            if let Some(sub) = self.subagent_stack.last_mut() {
                sub.heights_dirty = true;
            } else {
                self.timeline_heights_dirty = true;
            }
            return;
        }
        let pane_w = self.timeline_width;
        if let Some(sub) = self.subagent_stack.last_mut() {
            if let (Some(item), Some(h)) = (sub.items.get(item_ix), sub.heights.get_mut(item_ix)) {
                *h = crate::timeline_view::measure_timeline_item(item, &self.expanded_keys, pane_w);
            } else {
                sub.heights_dirty = true;
            }
        } else if let Some(detail) = &self.detail {
            if let (Some(item), Some(h)) = (
                detail.items.get(item_ix),
                self.timeline_heights.get_mut(item_ix),
            ) {
                *h = crate::timeline_view::measure_timeline_item(item, &self.expanded_keys, pane_w);
            } else {
                self.timeline_heights_dirty = true;
            }
        }
    }

    pub fn drill_into_subagent(&mut self, subagent: &SubagentRef) {
        let Some(store) = &self.store else {
            return;
        };
        match store.load_subagent_detail(&subagent.agent_id) {
            Ok(items) => {
                self.subagent_stack.push(SubagentViewState {
                    agent_id: subagent.agent_id.clone(),
                    agent_type: subagent.agent_type.clone(),
                    description: subagent.description.clone(),
                    duration_ms: subagent.duration_ms,
                    total_tokens: subagent.total_tokens,
                    items,
                    heights: Vec::new(),
                    heights_dirty: true,
                });
                self.pending_scroll_to_item = None;
                self.pending_scroll_y = Some(0.0);
                self.last_timeline_scroll_y = 0.0;
                self.pending_anchor = None;
            }
            Err(error) => self.error = Some(error.to_string()),
        }
    }

    pub fn pop_subagent(&mut self) -> bool {
        if self.subagent_stack.pop().is_some() {
            self.pending_scroll_to_item = None;
            self.pending_scroll_y = Some(0.0);
            self.last_timeline_scroll_y = 0.0;
            self.pending_anchor = None;
            true
        } else {
            false
        }
    }

    pub fn reload_memories(&mut self) {
        let Some(store) = &self.store else {
            self.all_memories.clear();
            self.filtered_memories.clear();
            self.active_memories_count = 0;
            self.archived_memories_count = 0;
            self.selected_memory_id = None;
            return;
        };
        let all_with_archived = store.list_memories(true).unwrap_or_default();
        self.active_memories_count = all_with_archived
            .iter()
            .filter(|m| !m.is_archived())
            .count();
        self.archived_memories_count = all_with_archived.iter().filter(|m| m.is_archived()).count();
        let query = self.memories_query.trim();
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

    pub fn find_memories(&mut self, query: &str) {
        if self.memories_query == query {
            return;
        }
        self.memories_query = query.to_owned();
        self.reload_memories();
    }

    pub fn set_memories_archived(&mut self, show_archived: bool) {
        if self.memories_show_archived == show_archived {
            return;
        }
        self.memories_show_archived = show_archived;
        self.recompute_filtered_memories();
    }

    pub fn set_memories_project(&mut self, project: Option<String>) {
        if self.memories_project_filter == project {
            return;
        }
        self.memories_project_filter = project;
        self.recompute_filtered_memories();
    }

    pub fn select_memory(&mut self, id: &str) {
        self.selected_memory_id = Some(id.to_owned());
    }

    pub fn create_metadata_never_index(&mut self, cx: &mut Cx) {
        match ensure_metadata_never_index(&self.paths.data_dir) {
            Ok(marker) => {
                self.metadata_never_index_present = marker.exists();
                self.status_notice = Some(format!(
                    "Spotlight exclusion active at {}",
                    marker.display()
                ));
                self.error = None;
                self.watch(cx);
            }
            Err(error) => self.error = Some(error.to_string()),
        }
    }

    pub fn reveal_filesystem_path(&mut self, path: &Path) {
        match reveal_path(path) {
            Ok(()) => {
                self.status_notice = Some(format!("Revealed {}", path.display()));
                self.error = None;
            }
            Err(error) => {
                self.error = Some(format!("Reveal failed for {}: {error}", path.display()));
            }
        }
    }

    pub fn run_obelisk_build_async(&mut self, cx: &mut Cx) {
        if self.build_in_progress {
            return;
        }
        self.build_in_progress = true;
        self.status_notice = Some("Running `obelisk --build` in background…".to_owned());
        self.error = None;
        let paths = self.paths.clone();
        let entity = cx.entity::<Viewer>();
        cx.spawn(
            &entity,
            move || trigger_obelisk_build(&paths),
            |viewer: &mut Viewer, result, cx| {
                viewer.build_in_progress = false;
                if result.succeeded {
                    viewer.status_notice = Some(format!(
                        "`{}` completed in {}ms",
                        result.command, result.duration_ms
                    ));
                    viewer.error = None;
                } else {
                    viewer.error = Some(format!(
                        "`{}` exited with {:?}: {}",
                        result.command,
                        result.exit_code,
                        result.stderr.lines().next().unwrap_or("build failed")
                    ));
                }
                viewer.last_build_result = Some(result);
                viewer.refresh();
                viewer.watch(cx);
            },
        );
    }

    pub fn back(&mut self, cx: &mut Cx) {
        match self.tab {
            Tab::Sessions => {
                if cx.is_focused("sessions-search") && !self.query.is_empty() {
                    self.find("");
                } else if self.pop_subagent() {
                    return;
                } else if !self.query.is_empty() {
                    self.find("");
                } else {
                    self.selected = None;
                    self.detail = None;
                    self.highlighted_message_uuid = None;
                    self.expanded_keys.clear();
                    self.summaries_expanded = false;
                    self.timeline_heights.clear();
                    self.timeline_heights_dirty = false;
                    self.pending_scroll_to_item = None;
                    self.pending_scroll_y = None;
                    self.pending_anchor = None;
                }
            }
            Tab::Memories => {
                if !self.memories_query.is_empty() {
                    self.find_memories("");
                }
            }
            Tab::Settings => {}
        }
        cx.blur();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_fts_snippet_guillemets_into_highlighted_segments() {
        assert_eq!(
            parse_fts_snippet_segments("opened «writer.lock.sqlite» in «WAL» mode"),
            vec![
                ("opened ".to_owned(), false),
                ("writer.lock.sqlite".to_owned(), true),
                (" in ".to_owned(), false),
                ("WAL".to_owned(), true),
                (" mode".to_owned(), false),
            ]
        );
        assert_eq!(
            parse_fts_snippet_segments("unclosed «match"),
            vec![("unclosed ".to_owned(), false), ("match".to_owned(), true),]
        );
        assert_eq!(
            parse_fts_snippet_segments("line1\nline2\t«hit»"),
            vec![("line1 line2 ".to_owned(), false), ("hit".to_owned(), true)]
        );
        assert_eq!(parse_fts_snippet_segments(""), vec![(String::new(), false)]);
    }
}
