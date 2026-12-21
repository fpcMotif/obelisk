// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::cell::RefCell;
use std::collections::HashSet;
use std::sync::Arc;

use obelisk_store::{
    AssembledSessionDetail, BuildCommandRunner, BuildRunOutput, CatalogueQuery, CatalogueSnapshot,
    IndexHealthSnapshot, MemoryRecord, MemorySchemaCaps, MemoryScope, ObeliskPaths,
    ObeliskStorageLayout, PragmaSnapshot, ProcessBuildRunner, ResolvedMemoryBody,
    SessionSummaryRow, ensure_spotlight_marker,
};
use rune::{
    App, AppHandle, AppSpec, Chrome, ColorScheme, Cx, El, Key, KeyEvent, TextEdit, Tx, Waker, col,
    el, row, spacer, text,
};
use rune_kit::{
    Badge, BadgeVariant, Button, ButtonVariant, ControlSize, SegmentedControl, SelectState,
};
use rune_theme_opencode::icons;

use crate::theme::{current_epoch_ms, obelisk_kit, obelisk_tokens, resolve_dark};
use crate::timeline_model::TimelineModel;
use crate::views::catalogue::render_sessions_workspace;
use crate::views::memories::render_memories_workspace;
use crate::views::settings::render_settings_workspace;
use crate::worker::{
    HydratedStatePayload, WorkerEngine, WorkerReply, WorkerRequest, WorkerTransport,
    spawn_sqlite_worker,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ActiveTab {
    #[default]
    Sessions,
    Memories,
    Settings,
}

impl ActiveTab {
    pub fn index(self) -> usize {
        match self {
            Self::Sessions => 0,
            Self::Memories => 1,
            Self::Settings => 2,
        }
    }

    pub fn from_index(idx: usize) -> Self {
        match idx {
            0 => Self::Sessions,
            1 => Self::Memories,
            _ => Self::Settings,
        }
    }
}

pub fn scheme_to_index(scheme: ColorScheme) -> usize {
    match scheme {
        ColorScheme::System => 0,
        ColorScheme::Dark => 1,
        ColorScheme::Light => 2,
    }
}

pub fn index_to_scheme(idx: usize) -> ColorScheme {
    match idx {
        0 => ColorScheme::System,
        1 => ColorScheme::Dark,
        _ => ColorScheme::Light,
    }
}

#[derive(Debug, Clone)]
pub struct SubagentInspection {
    pub agent_id: String,
    pub label: String,
    pub detail: AssembledSessionDetail,
    pub timeline: TimelineModel,
}

pub struct ObeliskApp {
    pub app_handle: Option<AppHandle<Self>>,
    pub color_scheme: ColorScheme,
    pub active_tab: ActiveTab,
    pub paths: ObeliskPaths,
    pub build_runner: Arc<dyn BuildCommandRunner>,
    pub worker: WorkerTransport,
    pub initial_loading: bool,
    pub reference_now_ms: f64,

    // Monotonic sequence counters for latest-wins worker requests
    next_seq: u64,
    latest_catalogue_seq: u64,
    latest_detail_seq: u64,
    latest_subagent_seq: u64,
    latest_memories_seq: u64,
    pub pending_worker_ops: usize,

    // Sessions Catalogue state
    pub search_edit: TextEdit,
    pub selected_source: Option<String>,
    pub selected_project: String,
    pub project_select: SelectState,
    pub include_quiet: bool,
    pub sort_desc: bool,
    pub catalogue: CatalogueSnapshot,
    pub session_row_keys: Vec<String>,
    pub catalogue_revision: u64,
    pub selected_session_id: Option<String>,
    pub selected_session_row_key: Option<String>,

    // Session Detail & Subagent Timeline state
    pub main_session_detail: Option<AssembledSessionDetail>,
    pub main_timeline: TimelineModel,
    pub active_subagent: Option<SubagentInspection>,
    pub open_disclosures: HashSet<String>,
    pub raw_tool_modes: HashSet<String>,
    pub loading_payloads: HashSet<String>,
    pub focused_message_uuid: Option<String>,
    pub timeline_revision: u64,

    // Memories state
    pub memory_scope: MemoryScope,
    pub memory_search_edit: TextEdit,
    pub memories: Vec<MemoryRecord>,
    pub memory_row_keys: Vec<String>,
    pub memories_revision: u64,
    pub selected_memory_id: Option<String>,
    pub selected_memory_row_key: Option<String>,
    pub selected_memory_body: ResolvedMemoryBody,
    pub memory_show_raw: bool,

    // Settings & Index Health state
    pub health: IndexHealthSnapshot,
    pub pragmas: Option<PragmaSnapshot>,
    pub memory_caps: MemorySchemaCaps,
    pub cache_used_bytes: i64,
    pub spotlight_status_note: Option<String>,
    pub rebuilding: bool,
    pub last_build_output: Option<Result<BuildRunOutput, String>>,
    pub last_error: Option<String>,
}

impl ObeliskApp {
    /// Zero-I/O initial state for sub-blink cold launch: Frame 1 paints window chrome immediately,
    /// and `App::on_ready` spawns the warm background SQLite worker immediately after Frame 1.
    pub fn new_deferred(
        paths: ObeliskPaths,
        build_runner: Arc<dyn BuildCommandRunner>,
        handle: Option<AppHandle<Self>>,
    ) -> Self {
        Self {
            app_handle: handle,
            color_scheme: ColorScheme::System,
            active_tab: ActiveTab::Sessions,
            paths,
            build_runner,
            worker: WorkerTransport::Deferred,
            initial_loading: true,
            reference_now_ms: current_epoch_ms(),
            next_seq: 1,
            latest_catalogue_seq: 0,
            latest_detail_seq: 0,
            latest_subagent_seq: 0,
            latest_memories_seq: 0,
            pending_worker_ops: 0,
            search_edit: TextEdit::default(),
            selected_source: None,
            selected_project: "__all__".to_owned(),
            project_select: SelectState::default(),
            include_quiet: false,
            sort_desc: true,
            catalogue: CatalogueSnapshot::default(),
            session_row_keys: Vec::new(),
            catalogue_revision: 1,
            selected_session_id: None,
            selected_session_row_key: None,
            main_session_detail: None,
            main_timeline: TimelineModel::default(),
            active_subagent: None,
            open_disclosures: HashSet::new(),
            raw_tool_modes: HashSet::new(),
            loading_payloads: HashSet::new(),
            focused_message_uuid: None,
            timeline_revision: 1,
            memory_scope: MemoryScope::Active,
            memory_search_edit: TextEdit::default(),
            memories: Vec::new(),
            memory_row_keys: Vec::new(),
            memories_revision: 1,
            selected_memory_id: None,
            selected_memory_row_key: None,
            selected_memory_body: ResolvedMemoryBody::Empty,
            memory_show_raw: false,
            health: IndexHealthSnapshot::default(),
            pragmas: None,
            memory_caps: MemorySchemaCaps::default(),
            cache_used_bytes: 0,
            spotlight_status_note: None,
            rebuilding: false,
            last_build_output: None,
            last_error: None,
        }
    }

    /// Deterministic pre-hydrated constructor for fast headless `#[test]` suites.
    pub fn new_for_test(
        paths: ObeliskPaths,
        build_runner: Arc<dyn BuildCommandRunner>,
        handle: Option<AppHandle<Self>>,
    ) -> Self {
        let mut app = Self::new_deferred(paths.clone(), build_runner, handle);
        let mut engine = WorkerEngine::new(paths);
        let payload = engine.hydrate(
            &app.current_catalogue_query(),
            None,
            app.memory_scope,
            None,
            None,
        );
        app.worker = WorkerTransport::Inline(Box::new(RefCell::new(engine)));
        app.apply_hydrated_payload(payload);
        app
    }

    pub fn has_pending_work(&self) -> bool {
        self.initial_loading || self.rebuilding || self.pending_worker_ops > 0
    }

    fn alloc_seq(&mut self) -> u64 {
        let seq = self.next_seq;
        self.next_seq = self.next_seq.wrapping_add(1);
        seq
    }

    pub fn attach_async_worker(&mut self, sender: std::sync::mpsc::Sender<WorkerRequest>) {
        self.worker = WorkerTransport::Async(sender);
        let seq = self.alloc_seq();
        self.latest_catalogue_seq = seq;
        self.latest_memories_seq = seq;
        let req = WorkerRequest::InitialHydrate {
            seq,
            catalogue_query: self.current_catalogue_query(),
            memory_scope: self.memory_scope,
            memory_search: self.normalized_memory_search(),
        };
        self.dispatch_worker_no_tx(req);
    }

    fn dispatch_worker(&mut self, req: WorkerRequest, tx: Option<&mut Tx>) {
        match &self.worker {
            WorkerTransport::Deferred => {}
            WorkerTransport::Async(sender) => {
                if sender.send(req).is_ok() {
                    self.pending_worker_ops += 1;
                }
            }
            WorkerTransport::Inline(_) => {
                // Temporarily swap out RefCell borrow cleanly before mutating `self`
                let reply = match &self.worker {
                    WorkerTransport::Inline(cell) => cell.borrow_mut().execute(req),
                    _ => unreachable!(),
                };
                self.apply_worker_reply_inner(reply, tx, false);
            }
        }
    }

    fn dispatch_worker_no_tx(&mut self, req: WorkerRequest) {
        self.dispatch_worker(req, None);
    }

    pub fn apply_worker_reply(&mut self, reply: WorkerReply, tx: &mut Tx) {
        self.apply_worker_reply_inner(reply, Some(tx), true);
    }

    fn apply_worker_reply_inner(
        &mut self,
        reply: WorkerReply,
        mut tx: Option<&mut Tx>,
        from_async: bool,
    ) {
        if from_async {
            self.pending_worker_ops = self.pending_worker_ops.saturating_sub(1);
        }

        match reply {
            WorkerReply::Hydrated { seq, payload } => {
                if seq >= self.latest_catalogue_seq {
                    self.apply_hydrated_payload(*payload);
                    if let Some(t) = tx.as_deref_mut() {
                        t.instant();
                    }
                }
            }
            WorkerReply::CatalogueLoaded { seq, result } => {
                if seq < self.latest_catalogue_seq {
                    return;
                }
                match result {
                    Ok(snapshot) => {
                        let prev_selected = self.selected_session_id.clone();
                        self.set_catalogue_snapshot(snapshot);
                        // Keep selected session if still visible; else select first row
                        let next_selected = prev_selected
                            .filter(|id| self.catalogue.sessions.iter().any(|s| s.id == *id))
                            .or_else(|| self.catalogue.sessions.first().map(|s| s.id.clone()));
                        if next_selected != self.selected_session_id {
                            if let Some(new_id) = next_selected {
                                self.select_session_internal(&new_id, None, tx.as_deref_mut());
                            } else {
                                self.selected_session_id = None;
                                self.selected_session_row_key = None;
                                self.main_session_detail = None;
                                self.main_timeline = TimelineModel::default();
                                self.active_subagent = None;
                                self.timeline_revision = self.timeline_revision.wrapping_add(1);
                            }
                        }
                    }
                    Err(err) => {
                        self.last_error = Some(err);
                    }
                }
                if let Some(t) = tx.as_deref_mut() {
                    t.instant();
                }
            }
            WorkerReply::SessionDetailLoaded {
                seq,
                session_id,
                result,
            } => {
                if seq < self.latest_detail_seq
                    || self.selected_session_id.as_deref() != Some(session_id.as_str())
                {
                    return;
                }
                match result {
                    Ok(Some(detail)) => {
                        self.main_timeline = TimelineModel::from_detail(&detail);
                        self.main_session_detail = Some(detail);
                        self.active_subagent = None;
                        self.timeline_revision = self.timeline_revision.wrapping_add(1);
                        if let (Some(target_uuid), Some(t)) =
                            (self.focused_message_uuid.as_deref(), tx.as_deref_mut())
                        {
                            t.scroll_into_view(format!("msg-row-{target_uuid}"));
                        }
                    }
                    Ok(None) => {
                        self.main_timeline = TimelineModel::default();
                        self.main_session_detail = None;
                        self.timeline_revision = self.timeline_revision.wrapping_add(1);
                    }
                    Err(err) => {
                        self.last_error = Some(err);
                    }
                }
                if let Some(t) = tx {
                    t.instant();
                }
            }
            WorkerReply::SubagentDetailLoaded {
                seq,
                agent_id,
                result,
            } => {
                if seq < self.latest_subagent_seq {
                    return;
                }
                match result {
                    Ok(detail) => {
                        let label = self
                            .active_subagent
                            .as_ref()
                            .filter(|sa| sa.agent_id == agent_id)
                            .map(|sa| sa.label.clone())
                            .unwrap_or_else(|| agent_id.clone());
                        let timeline = TimelineModel::from_detail(&detail);
                        self.active_subagent = Some(SubagentInspection {
                            agent_id,
                            label,
                            detail,
                            timeline,
                        });
                        self.timeline_revision = self.timeline_revision.wrapping_add(1);
                        if let Some(t) = tx.as_deref_mut() {
                            t.scroll_to_y("timeline-scroll", 0.0);
                            t.instant();
                        }
                    }
                    Err(err) => {
                        self.last_error = Some(err);
                    }
                }
            }
            WorkerReply::FullToolInputLoaded { call_id, result } => {
                self.loading_payloads.remove(&call_id);
                if let Ok(Some(full_input)) = result {
                    let mut changed = self
                        .main_timeline
                        .apply_full_tool_input(&call_id, full_input.clone());
                    if let Some(sub) = &mut self.active_subagent {
                        changed |= sub.timeline.apply_full_tool_input(&call_id, full_input);
                    }
                    if changed {
                        self.timeline_revision = self.timeline_revision.wrapping_add(1);
                    }
                }
            }
            WorkerReply::FullToolResultLoaded {
                tool_use_id,
                result,
            } => {
                self.loading_payloads.remove(&tool_use_id);
                if let Ok(Some(full_content)) = result {
                    let mut changed = self
                        .main_timeline
                        .apply_full_tool_result(&tool_use_id, full_content.clone());
                    if let Some(sub) = &mut self.active_subagent {
                        changed |= sub
                            .timeline
                            .apply_full_tool_result(&tool_use_id, full_content);
                    }
                    if changed {
                        self.timeline_revision = self.timeline_revision.wrapping_add(1);
                    }
                }
            }
            WorkerReply::MemoriesLoaded {
                seq,
                records,
                selected_id,
                selected_body,
                caps,
            } => {
                if seq < self.latest_memories_seq {
                    return;
                }
                self.memory_caps = caps;
                match records {
                    Ok(list) => {
                        self.set_memories_list(list, selected_id, selected_body);
                    }
                    Err(err) => {
                        self.last_error = Some(err);
                    }
                }
                if let Some(t) = tx {
                    t.instant();
                }
            }
            WorkerReply::MemoryBodyResolved {
                memory_id, body, ..
            } => {
                if self.selected_memory_id.as_deref() == Some(memory_id.as_str()) {
                    self.selected_memory_body = body;
                    if let Some(t) = tx {
                        t.instant();
                    }
                }
            }
            WorkerReply::RefreshChecked { outcome, .. } => {
                if outcome.changed {
                    if let Some(payload) = outcome.payload {
                        self.apply_hydrated_payload(payload);
                    }
                    if let Some((agent_id, detail)) = outcome.subagent_detail {
                        let label = self
                            .active_subagent
                            .as_ref()
                            .map(|sa| sa.label.clone())
                            .unwrap_or_else(|| agent_id.clone());
                        let timeline = TimelineModel::from_detail(&detail);
                        self.active_subagent = Some(SubagentInspection {
                            agent_id,
                            label,
                            detail,
                            timeline,
                        });
                    }
                    if let Some(t) = tx {
                        t.instant();
                    }
                }
            }
            WorkerReply::SettingsHealthLoaded {
                health,
                pragmas,
                cache_used_bytes,
                ..
            } => {
                self.health = health;
                if pragmas.is_some() {
                    self.pragmas = pragmas;
                }
                self.cache_used_bytes = cache_used_bytes;
            }
            WorkerReply::MemoryTrimmed { cache_used_bytes } => {
                self.cache_used_bytes = cache_used_bytes;
            }
        }
    }

    fn apply_hydrated_payload(&mut self, payload: HydratedStatePayload) {
        self.initial_loading = false;
        self.paths = payload.paths;
        self.set_catalogue_snapshot(payload.catalogue);
        self.selected_session_id = payload.selected_session_id;
        self.selected_session_row_key = self
            .selected_session_id
            .as_ref()
            .map(|id| format!("session-row-{id}"));
        if let Some(detail) = payload.initial_detail {
            self.main_timeline = TimelineModel::from_detail(&detail);
            self.main_session_detail = Some(detail);
        } else {
            self.main_timeline = TimelineModel::default();
            self.main_session_detail = None;
        }
        self.timeline_revision = self.timeline_revision.wrapping_add(1);

        self.set_memories_list(
            payload.memories,
            payload.selected_memory_id,
            payload.selected_memory_body,
        );
        self.health = payload.health;
        self.pragmas = payload.pragmas;
        self.memory_caps = payload.memory_caps;
        self.cache_used_bytes = payload.cache_used_bytes;
        if let Some(err) = payload.error {
            self.last_error = Some(err);
        }
    }

    fn set_catalogue_snapshot(&mut self, snapshot: CatalogueSnapshot) {
        self.session_row_keys = snapshot
            .sessions
            .iter()
            .map(|s| format!("session-row-{}", s.id))
            .collect();
        self.catalogue = snapshot;
        self.catalogue_revision = self.catalogue_revision.wrapping_add(1);
    }

    fn set_memories_list(
        &mut self,
        list: Vec<MemoryRecord>,
        selected_id: Option<String>,
        selected_body: ResolvedMemoryBody,
    ) {
        self.memory_row_keys = list
            .iter()
            .map(|m| format!("memory-row-{}", m.id))
            .collect();
        self.memories = list;
        self.selected_memory_id = selected_id;
        self.selected_memory_row_key = self
            .selected_memory_id
            .as_ref()
            .map(|id| format!("memory-row-{id}"));
        self.selected_memory_body = selected_body;
        self.memories_revision = self.memories_revision.wrapping_add(1);
    }

    pub fn current_catalogue_query(&self) -> CatalogueQuery {
        let search = {
            let trimmed = self.search_edit.text.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_owned())
            }
        };
        let project = if self.selected_project == "__all__" {
            None
        } else {
            Some(self.selected_project.clone())
        };
        CatalogueQuery {
            source: self.selected_source.clone(),
            project,
            search,
            include_quiet: self.include_quiet,
            sort_desc: self.sort_desc,
            limit: 500,
            offset: 0,
        }
    }

    fn normalized_memory_search(&self) -> Option<String> {
        let trimmed = self.memory_search_edit.text.trim();
        if trimmed.is_empty() {
            None
        } else {
            Some(trimmed.to_owned())
        }
    }

    pub fn has_active_catalogue_filters(&self) -> bool {
        self.selected_source.is_some()
            || self.selected_project != "__all__"
            || !self.search_edit.text.trim().is_empty()
    }

    pub fn active_highlight_query(&self) -> String {
        self.search_edit.text.trim().to_owned()
    }

    pub fn current_timeline(&self) -> &TimelineModel {
        if let Some(sub) = &self.active_subagent {
            &sub.timeline
        } else {
            &self.main_timeline
        }
    }

    pub fn current_session_summary(&self) -> Option<&SessionSummaryRow> {
        if let Some(sub) = &self.active_subagent
            && let Some(ses) = &sub.detail.session
        {
            return Some(ses);
        }
        self.main_session_detail
            .as_ref()
            .and_then(|d| d.session.as_ref())
            .or_else(|| {
                let id = self.selected_session_id.as_deref()?;
                self.catalogue.sessions.iter().find(|s| s.id == id)
            })
    }

    pub fn selected_memory(&self) -> Option<&MemoryRecord> {
        let id = self.selected_memory_id.as_deref()?;
        self.memories.iter().find(|m| m.id == id)
    }

    // --- UI Event Actions ---

    pub fn set_active_tab(&mut self, tab: ActiveTab, tx: &mut Tx) {
        if self.active_tab == tab {
            return;
        }
        self.active_tab = tab;
        if tab == ActiveTab::Settings {
            let seq = self.alloc_seq();
            self.dispatch_worker(WorkerRequest::RefreshSettingsHealth { seq }, Some(tx));
        }
    }

    pub fn set_color_scheme(&mut self, scheme: ColorScheme, tx: &mut Tx) {
        self.color_scheme = scheme;
        tx.set_color_scheme(scheme);
        if let Some(h) = &self.app_handle {
            h.set_color_scheme(scheme);
        }
    }

    pub fn cycle_color_scheme(&mut self, tx: &mut Tx) {
        let next = match self.color_scheme {
            ColorScheme::System => ColorScheme::Dark,
            ColorScheme::Dark => ColorScheme::Light,
            ColorScheme::Light => ColorScheme::System,
        };
        self.set_color_scheme(next, tx);
    }

    pub fn request_catalogue_reload(&mut self, tx: &mut Tx) {
        let seq = self.alloc_seq();
        self.latest_catalogue_seq = seq;
        let query = self.current_catalogue_query();
        self.dispatch_worker(WorkerRequest::QueryCatalogue { seq, query }, Some(tx));
    }

    pub fn on_catalogue_search_changed(&mut self, tx: &mut Tx) {
        self.timeline_revision = self.timeline_revision.wrapping_add(1);
        self.request_catalogue_reload(tx);
    }

    pub fn clear_catalogue_search(&mut self, tx: &mut Tx) {
        self.search_edit.replace_text(String::new());
        self.focused_message_uuid = None;
        self.timeline_revision = self.timeline_revision.wrapping_add(1);
        self.request_catalogue_reload(tx);
    }

    pub fn set_source_filter(&mut self, source: Option<String>, tx: &mut Tx) {
        if self.selected_source == source {
            // Clicking an active provider pill toggles back to All
            self.selected_source = None;
        } else {
            self.selected_source = source;
        }
        self.request_catalogue_reload(tx);
    }

    pub fn set_project_filter(&mut self, project_id: &str, tx: &mut Tx) {
        self.selected_project = project_id.to_owned();
        self.request_catalogue_reload(tx);
    }

    pub fn toggle_include_quiet(&mut self, tx: &mut Tx) {
        self.include_quiet = !self.include_quiet;
        self.request_catalogue_reload(tx);
    }

    pub fn toggle_sort_direction(&mut self, tx: &mut Tx) {
        self.sort_desc = !self.sort_desc;
        self.request_catalogue_reload(tx);
    }

    pub fn reset_catalogue_filters(&mut self, tx: &mut Tx) {
        self.selected_source = None;
        self.selected_project = "__all__".to_owned();
        self.search_edit.replace_text(String::new());
        self.focused_message_uuid = None;
        self.request_catalogue_reload(tx);
    }

    pub fn select_session(&mut self, session_id: &str, tx: &mut Tx) {
        self.select_session_internal(session_id, None, Some(tx));
    }

    pub fn open_session_and_focus_message(
        &mut self,
        session_id: &str,
        message_uuid: Option<&str>,
        tx: &mut Tx,
    ) {
        self.select_session_internal(session_id, message_uuid, Some(tx));
    }

    fn select_session_internal(
        &mut self,
        session_id: &str,
        focus_msg: Option<&str>,
        mut tx: Option<&mut Tx>,
    ) {
        let same_session = self.selected_session_id.as_deref() == Some(session_id)
            && self.main_session_detail.is_some();
        self.selected_session_id = Some(session_id.to_owned());
        self.selected_session_row_key = Some(format!("session-row-{session_id}"));
        self.active_subagent = None;
        self.focused_message_uuid = focus_msg.map(str::to_owned);
        self.catalogue_revision = self.catalogue_revision.wrapping_add(1);
        self.timeline_revision = self.timeline_revision.wrapping_add(1);

        if same_session {
            if let (Some(uuid), Some(t)) = (focus_msg, tx.as_deref_mut()) {
                t.scroll_into_view(format!("msg-row-{uuid}"));
            }
            return;
        }

        self.open_disclosures.clear();
        self.raw_tool_modes.clear();
        self.loading_payloads.clear();

        let seq = self.alloc_seq();
        self.latest_detail_seq = seq;
        self.dispatch_worker(
            WorkerRequest::LoadSessionDetail {
                seq,
                session_id: session_id.to_owned(),
            },
            tx,
        );
    }

    pub fn inspect_subagent(&mut self, agent_id: &str, label: &str, tx: &mut Tx) {
        // Pre-seed label so reply retains human-readable breadcrumb title
        self.active_subagent = Some(SubagentInspection {
            agent_id: agent_id.to_owned(),
            label: label.to_owned(),
            detail: AssembledSessionDetail::default(),
            timeline: TimelineModel::default(),
        });
        let seq = self.alloc_seq();
        self.latest_subagent_seq = seq;
        self.dispatch_worker(
            WorkerRequest::LoadSubagentDetail {
                seq,
                agent_id: agent_id.to_owned(),
            },
            Some(tx),
        );
    }

    pub fn back_to_main_session(&mut self, tx: &mut Tx) {
        if self.active_subagent.take().is_some() {
            self.timeline_revision = self.timeline_revision.wrapping_add(1);
            tx.instant();
        }
    }

    pub fn is_disclosure_open(&self, key: &str) -> bool {
        self.open_disclosures.contains(key)
    }

    pub fn toggle_disclosure(&mut self, key: &str) {
        if !self.open_disclosures.remove(key) {
            self.open_disclosures.insert(key.to_owned());
        }
        self.timeline_revision = self.timeline_revision.wrapping_add(1);
    }

    pub fn is_tool_raw_mode(&self, call_id: &str) -> bool {
        self.raw_tool_modes.contains(call_id)
    }

    pub fn toggle_tool_raw_mode(&mut self, call_id: &str) {
        if !self.raw_tool_modes.remove(call_id) {
            self.raw_tool_modes.insert(call_id.to_owned());
            // Ensure the tool card expands so the raw JSON is immediately visible
            self.open_disclosures.insert(format!("tool-{call_id}"));
        }
        self.timeline_revision = self.timeline_revision.wrapping_add(1);
    }

    pub fn is_payload_loading(&self, call_id: &str) -> bool {
        self.loading_payloads.contains(call_id)
    }

    pub fn request_full_tool_payload(
        &mut self,
        call_id: &str,
        need_input: bool,
        need_result: bool,
    ) {
        self.loading_payloads.insert(call_id.to_owned());
        self.open_disclosures.insert(format!("tool-{call_id}"));
        self.timeline_revision = self.timeline_revision.wrapping_add(1);
        if need_input {
            self.dispatch_worker_no_tx(WorkerRequest::LoadFullToolInput {
                call_id: call_id.to_owned(),
            });
        }
        if need_result {
            self.dispatch_worker_no_tx(WorkerRequest::LoadFullToolResult {
                tool_use_id: call_id.to_owned(),
            });
        }
    }

    // --- Memories Actions ---

    pub fn set_memory_scope(&mut self, scope: MemoryScope, tx: &mut Tx) {
        if self.memory_scope == scope {
            return;
        }
        self.memory_scope = scope;
        self.request_memories_reload(tx);
    }

    pub fn on_memory_search_changed(&mut self, tx: &mut Tx) {
        self.request_memories_reload(tx);
    }

    pub fn clear_memory_search(&mut self, tx: &mut Tx) {
        self.memory_search_edit.replace_text(String::new());
        self.request_memories_reload(tx);
    }

    fn request_memories_reload(&mut self, tx: &mut Tx) {
        let seq = self.alloc_seq();
        self.latest_memories_seq = seq;
        let search = self.normalized_memory_search();
        let preferred_id = self.selected_memory_id.clone();
        self.dispatch_worker(
            WorkerRequest::QueryMemories {
                seq,
                scope: self.memory_scope,
                search,
                preferred_id,
            },
            Some(tx),
        );
    }

    pub fn select_memory(&mut self, memory_id: &str, tx: &mut Tx) {
        if self.selected_memory_id.as_deref() == Some(memory_id) {
            return;
        }
        self.selected_memory_id = Some(memory_id.to_owned());
        self.selected_memory_row_key = Some(format!("memory-row-{memory_id}"));
        self.memories_revision = self.memories_revision.wrapping_add(1);

        if let Some(record) = self.memories.iter().find(|m| m.id == memory_id).cloned() {
            let seq = self.alloc_seq();
            self.dispatch_worker(WorkerRequest::ResolveMemoryBody { seq, record }, Some(tx));
        }
    }

    pub fn jump_from_memory_to_session(
        &mut self,
        session_id: &str,
        message_start: Option<&str>,
        tx: &mut Tx,
    ) {
        self.active_tab = ActiveTab::Sessions;
        // If current catalogue filters exclude the target session, widen filters so it is visible
        let in_current = self.catalogue.sessions.iter().any(|s| s.id == session_id);
        if !in_current && (self.has_active_catalogue_filters() || !self.include_quiet) {
            self.selected_source = None;
            self.selected_project = "__all__".to_owned();
            self.search_edit.replace_text(String::new());
            self.include_quiet = true;
            self.request_catalogue_reload(tx);
        }
        self.select_session_internal(session_id, message_start, Some(tx));
        tx.scroll_into_view(format!("session-row-{session_id}"));
    }

    // --- Settings, Refresh & Build Actions ---

    pub fn check_external_changes(&mut self, force: bool, tx: &mut Tx) {
        let seq = self.alloc_seq();
        self.latest_catalogue_seq = seq;
        let req = WorkerRequest::CheckRefresh {
            seq,
            force,
            catalogue_query: self.current_catalogue_query(),
            active_session_id: self.selected_session_id.clone(),
            active_subagent_id: self.active_subagent.as_ref().map(|sa| sa.agent_id.clone()),
            memory_scope: self.memory_scope,
            memory_search: self.normalized_memory_search(),
            preferred_memory_id: self.selected_memory_id.clone(),
        };
        self.dispatch_worker(req, Some(tx));
    }

    pub fn create_spotlight_marker(&mut self) {
        match ensure_spotlight_marker(&self.paths) {
            Ok(marker) => {
                self.health.spotlight_excluded = true;
                self.spotlight_status_note = Some(format!(
                    "Spotlight exclusion marker active at {}",
                    marker.display()
                ));
            }
            Err(err) => {
                self.spotlight_status_note =
                    Some(format!("Could not create .metadata_never_index: {err}"));
            }
        }
    }

    pub fn request_trim_memory(&mut self, drop_prepared_statements: bool) {
        self.dispatch_worker_no_tx(WorkerRequest::TrimMemory {
            drop_prepared_statements,
        });
    }

    pub fn trigger_rebuild_index(&mut self, tx: &mut Tx) {
        if self.rebuilding {
            return;
        }
        self.rebuilding = true;
        let runner = Arc::clone(&self.build_runner);
        let paths = self.paths.clone();

        if let Some(handle) = self.app_handle.clone() {
            rune::task::spawn("obelisk-build", move || {
                let outcome = runner.run_build(&paths);
                handle.update(move |s, tx| {
                    s.on_rebuild_finished(outcome, tx);
                });
            })
            .ok();
        } else {
            let outcome = runner.run_build(&paths);
            self.on_rebuild_finished(outcome, tx);
        }
    }

    fn on_rebuild_finished(&mut self, outcome: Result<BuildRunOutput, String>, tx: &mut Tx) {
        self.rebuilding = false;
        let succeeded = matches!(&outcome, Ok(out) if out.ok);
        self.last_build_output = Some(outcome);
        if succeeded {
            self.check_external_changes(true, tx);
        } else {
            tx.instant();
        }
    }

    // --- Keyboard Navigation Helpers ---

    fn step_list_selection(&mut self, delta: isize, tx: &mut Tx) -> bool {
        match self.active_tab {
            ActiveTab::Sessions => {
                if self.catalogue.sessions.is_empty() {
                    return false;
                }
                let current_idx = self
                    .selected_session_id
                    .as_deref()
                    .and_then(|id| self.catalogue.sessions.iter().position(|s| s.id == id))
                    .unwrap_or(0);
                let len = self.catalogue.sessions.len() as isize;
                let next_idx = (current_idx as isize + delta).clamp(0, len - 1) as usize;
                let next_id = self.catalogue.sessions[next_idx].id.clone();
                self.select_session(&next_id, tx);
                tx.scroll_into_view(format!("session-row-{next_id}"));
                true
            }
            ActiveTab::Memories => {
                if self.memories.is_empty() {
                    return false;
                }
                let current_idx = self
                    .selected_memory_id
                    .as_deref()
                    .and_then(|id| self.memories.iter().position(|m| m.id == id))
                    .unwrap_or(0);
                let len = self.memories.len() as isize;
                let next_idx = (current_idx as isize + delta).clamp(0, len - 1) as usize;
                let next_id = self.memories[next_idx].id.clone();
                self.select_memory(&next_id, tx);
                tx.scroll_into_view(format!("memory-row-{next_id}"));
                true
            }
            ActiveTab::Settings => false,
        }
    }
}

fn on_setup(_s: &mut ObeliskApp, _waker: Waker) {}

/// Strictly event-driven (`0.0%` idle CPU): returns `true` ONLY when visible state changed!
fn on_poll(_s: &mut ObeliskApp, _now: f64, _tx: &mut Tx) -> bool {
    false
}

fn on_key(s: &mut ObeliskApp, ev: &KeyEvent, tx: &mut Tx) -> bool {
    let primary = ev.mods.cmd || ev.mods.ctrl;

    // Cmd/Ctrl + 1/2/3/K/F/R (supports both Key::Command(ch) and Key::Text with cmd/ctrl mods)
    if !ev.mods.alt && !ev.mods.shift {
        let cmd_char = match &ev.key {
            Key::Command(ch) => Some(ch.to_ascii_lowercase()),
            Key::Text(t) if primary && t.chars().count() == 1 => {
                t.chars().next().map(|c| c.to_ascii_lowercase())
            }
            _ => None,
        };
        if let Some(ch) = cmd_char {
            match ch {
                '1' => {
                    s.set_active_tab(ActiveTab::Sessions, tx);
                    return true;
                }
                '2' => {
                    s.set_active_tab(ActiveTab::Memories, tx);
                    return true;
                }
                '3' => {
                    s.set_active_tab(ActiveTab::Settings, tx);
                    return true;
                }
                'k' | 'f' => {
                    return focus_active_search(s, tx);
                }
                'r' => {
                    s.check_external_changes(false, tx);
                    return true;
                }
                _ => {}
            }
        }
    }

    if ev.key == Key::Escape {
        match s.active_tab {
            ActiveTab::Sessions => {
                if !s.search_edit.text.is_empty() {
                    s.clear_catalogue_search(tx);
                    return true;
                }
                if s.active_subagent.is_some() {
                    s.back_to_main_session(tx);
                    return true;
                }
            }
            ActiveTab::Memories => {
                if !s.memory_search_edit.text.is_empty() {
                    s.clear_memory_search(tx);
                    return true;
                }
            }
            ActiveTab::Settings => {}
        }
        return false;
    }

    if tx.text_focused() {
        return false;
    }

    match &ev.key {
        Key::Text(ch) if !primary && !ev.mods.alt => match ch.as_str() {
            "/" => focus_active_search(s, tx),
            "s" if s.active_tab == ActiveTab::Sessions => {
                s.toggle_sort_direction(tx);
                true
            }
            "j" => s.step_list_selection(1, tx),
            "k" => s.step_list_selection(-1, tx),
            _ => false,
        },
        Key::Down if !primary => s.step_list_selection(1, tx),
        Key::Up if !primary => s.step_list_selection(-1, tx),
        Key::Enter if !primary => match s.active_tab {
            ActiveTab::Sessions => {
                if let Some(id) = s.selected_session_id.clone() {
                    s.select_session(&id, tx);
                    true
                } else {
                    false
                }
            }
            ActiveTab::Memories => {
                if let Some(id) = s.selected_memory_id.clone() {
                    s.select_memory(&id, tx);
                    true
                } else {
                    false
                }
            }
            ActiveTab::Settings => false,
        },
        _ => false,
    }
}

fn focus_active_search(s: &mut ObeliskApp, tx: &mut Tx) -> bool {
    match s.active_tab {
        ActiveTab::Sessions => {
            tx.focus("catalogue-search/value/input", true);
            true
        }
        ActiveTab::Memories => {
            tx.focus("memories-search/value/input", true);
            true
        }
        ActiveTab::Settings => {
            s.set_active_tab(ActiveTab::Sessions, tx);
            tx.focus("catalogue-search/value/input", true);
            true
        }
    }
}

pub fn view(s: &ObeliskApp, cx: &mut Cx<ObeliskApp>) -> El {
    let dark = resolve_dark(s.color_scheme, cx);
    let k = obelisk_kit(dark);
    let mut layer: Vec<El> = Vec::new();

    let header = render_primary_header(s, cx, &k);
    let content = match s.active_tab {
        ActiveTab::Sessions => render_sessions_workspace(s, &k, &mut layer),
        ActiveTab::Memories => render_memories_workspace(s, &k),
        ActiveTab::Settings => render_settings_workspace(s, &k),
    };

    let base = col()
        .key("obelisk-root")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(k.c.page)
        .child(header)
        .child(col().w_full().grow(1.0).min_h(0.0).child(content));

    rune_kit::root(base, layer)
}

fn render_primary_header(s: &ObeliskApp, cx: &Cx<ObeliskApp>, k: &rune_kit::Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let left_pad = cx.titlebar_inset().max(16.0);

    let brand = row()
        .gap(8.0)
        .center_y()
        .window_drag()
        .child(
            // Crisp Obelisk vertical pillar glyph
            el().w(4.0).h(18.0).radius(2.0).fill(tok.accent),
        )
        .child(text("Obelisk").font(k.ty.ui_medium).color(k.c.text_strong));

    let nav_tabs = SegmentedControl::new(
        &["Sessions", "Memories", "Settings"],
        Some(s.active_tab.index()),
    )
    .key("primary-nav")
    .as_tabs()
    .fit()
    .on_pick(|s: &mut ObeliskApp, idx, tx| {
        s.set_active_tab(ActiveTab::from_index(idx), tx);
    })
    .build(k);

    let status_pill = if s.initial_loading {
        Badge::new("Loading index…")
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k)
    } else if s.catalogue.db_missing {
        Badge::new("DB missing")
            .variant(BadgeVariant::Warning)
            .mono()
            .non_live()
            .build(k)
    } else {
        Badge::new(format!("{} sessions", s.catalogue.total_session_count))
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k)
    };

    let refresh_btn = Button::new("Refresh")
        .control_size(ControlSize::Small)
        .variant(ButtonVariant::GhostMuted)
        .icon(&icons::REFRESH)
        .help("Check WAL stamp for external index updates (⌘R)")
        .on_press(|s: &mut ObeliskApp, tx: &mut Tx| {
            s.check_external_changes(false, tx);
        })
        .build(k)
        .key("btn-refresh");

    let scheme_label = match s.color_scheme {
        ColorScheme::System => "Theme: System",
        ColorScheme::Dark => "Theme: Dark",
        ColorScheme::Light => "Theme: Light",
    };
    let theme_btn = Button::new(scheme_label)
        .control_size(ControlSize::Small)
        .variant(ButtonVariant::GhostMuted)
        .icon(&icons::APPEARANCE)
        .help("Cycle color scheme (System / Dark / Light)")
        .on_press(|s: &mut ObeliskApp, tx: &mut Tx| {
            s.cycle_color_scheme(tx);
        })
        .build(k)
        .key("btn-theme-toggle");

    row()
        .key("primary-header")
        .w_full()
        .h(46.0)
        .pl(left_pad)
        .pr(14.0)
        .gap(14.0)
        .center_y()
        .fill(k.c.bg_deep)
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
        .window_drag()
        .child(brand)
        .child(nav_tabs)
        .child(spacer().window_drag())
        .child(status_pill)
        .child(refresh_btn)
        .child(theme_btn)
}

fn base_app_spec() -> AppSpec<ObeliskApp> {
    AppSpec::<ObeliskApp> {
        min_size: Some((860.0, 560.0)),
        fonts: rune_theme_opencode::FONTS,
        families: rune_theme_opencode::FAMILIES,
        setup: Some(on_setup),
        poll: Some(on_poll),
        on_key: Some(on_key),
        scenes: &[
            ("default", |_| {}),
            ("dark", |s| s.color_scheme = ColorScheme::Dark),
            ("light", |s| s.color_scheme = ColorScheme::Light),
        ],
        ..AppSpec::without_init("Obelisk", (1280.0, 820.0), view)
    }
}

/// Builds the production native app, resolving storage paths from the process environment
/// and deferring all SQLite opening & queries to `App::on_ready` after Frame 1 presents.
pub fn build_app_from_process() -> App<ObeliskApp> {
    let paths = ObeliskPaths::resolve_from_process().unwrap_or_else(|_| {
        let fallback_home = std::path::PathBuf::from(".");
        ObeliskPaths {
            layout: ObeliskStorageLayout::Legacy,
            config_dir: fallback_home.join(".obelisk"),
            data_dir: fallback_home.join(".obelisk"),
            settings_path: fallback_home.join(".obelisk").join("settings.json"),
            db_path: fallback_home.join(".obelisk").join("obelisk.sqlite"),
            writer_lock_path: fallback_home.join(".obelisk").join("writer.lock.sqlite"),
            recap_dir: fallback_home.join(".obelisk").join("recap"),
            spotlight_marker_path: fallback_home.join(".obelisk").join(".metadata_never_index"),
            legacy_dir: fallback_home.join(".obelisk"),
            legacy_db_path: fallback_home.join(".claude").join("obelisk.sqlite"),
        }
    });
    build_app_with_paths(paths, Arc::new(ProcessBuildRunner::default()))
}

/// Builds the app with deferred post-Frame-1 SQLite worker startup (`App::on_ready`).
pub fn build_app_with_paths(
    paths: ObeliskPaths,
    build_runner: Arc<dyn BuildCommandRunner>,
) -> App<ObeliskApp> {
    let app = App::new(base_app_spec())
        .color_scheme(ColorScheme::System)
        .chrome(Chrome {
            full_size_content: true,
            traffic_lights: Some((16.0, 18.0)),
            drag_regions: true,
        })
        .on_rest(|s: &mut ObeliskApp, _| {
            // Trim SQLite page cache when window settles at rest
            s.request_trim_memory(false);
            false
        });

    let handle = app.handle();
    let init_handle = handle.clone();
    let ready_handle = handle.clone();
    let ready_paths = paths.clone();

    app.init(move || ObeliskApp::new_deferred(paths, build_runner, Some(init_handle)))
        .on_ready(move |_| {
            let deliver_handle = ready_handle.clone();
            let worker_tx = spawn_sqlite_worker(ready_paths.clone(), move |reply| {
                deliver_handle.update(move |s, tx| {
                    s.apply_worker_reply(reply, tx);
                });
            });
            ready_handle.update(move |s, tx| {
                s.attach_async_worker(worker_tx);
                tx.instant();
            });
        })
}

/// Builds the app pre-hydrated synchronously via [`ObeliskApp::new_for_test`] for headless UI tests.
pub fn build_app_for_test(
    paths: ObeliskPaths,
    build_runner: Arc<dyn BuildCommandRunner>,
) -> App<ObeliskApp> {
    let app = App::new(base_app_spec())
        .color_scheme(ColorScheme::System)
        .chrome(Chrome {
            full_size_content: true,
            traffic_lights: Some((16.0, 18.0)),
            drag_regions: true,
        });

    let handle = app.handle();
    app.init(move || ObeliskApp::new_for_test(paths, build_runner, Some(handle)))
}
