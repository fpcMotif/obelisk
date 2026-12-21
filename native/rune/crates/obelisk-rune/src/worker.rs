// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::cell::RefCell;
use std::ops::ControlFlow;
use std::sync::mpsc::{self, Sender};

use obelisk_store::{
    AssembledSessionDetail, CatalogueQuery, CatalogueSnapshot, IndexHealthSnapshot, MemoryRecord,
    MemorySchemaCaps, MemoryScope, ObeliskPaths, ObeliskStore, PayloadPolicy, PragmaSnapshot,
    ResolvedMemoryBody, StoreError, StoreOpenConfig, load_index_health_for_paths,
    resolve_memory_body,
};

use crate::theme::current_epoch_ms;

#[derive(Debug, Clone)]
pub struct HydratedStatePayload {
    pub paths: ObeliskPaths,
    pub catalogue: CatalogueSnapshot,
    pub selected_session_id: Option<String>,
    pub initial_detail: Option<AssembledSessionDetail>,
    pub memories: Vec<MemoryRecord>,
    pub selected_memory_id: Option<String>,
    pub selected_memory_body: ResolvedMemoryBody,
    pub health: IndexHealthSnapshot,
    pub pragmas: Option<PragmaSnapshot>,
    pub memory_caps: MemorySchemaCaps,
    pub cache_used_bytes: i64,
    pub error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct RefreshOutcome {
    pub changed: bool,
    pub payload: Option<HydratedStatePayload>,
    pub subagent_detail: Option<(String, AssembledSessionDetail)>,
}

#[derive(Debug, Clone)]
pub enum WorkerRequest {
    InitialHydrate {
        seq: u64,
        catalogue_query: CatalogueQuery,
        memory_scope: MemoryScope,
        memory_search: Option<String>,
    },
    QueryCatalogue {
        seq: u64,
        query: CatalogueQuery,
    },
    LoadSessionDetail {
        seq: u64,
        session_id: String,
    },
    LoadSubagentDetail {
        seq: u64,
        agent_id: String,
    },
    LoadFullToolInput {
        call_id: String,
    },
    LoadFullToolResult {
        tool_use_id: String,
    },
    QueryMemories {
        seq: u64,
        scope: MemoryScope,
        search: Option<String>,
        preferred_id: Option<String>,
    },
    ResolveMemoryBody {
        seq: u64,
        record: MemoryRecord,
    },
    CheckRefresh {
        seq: u64,
        force: bool,
        catalogue_query: CatalogueQuery,
        active_session_id: Option<String>,
        active_subagent_id: Option<String>,
        memory_scope: MemoryScope,
        memory_search: Option<String>,
        preferred_memory_id: Option<String>,
    },
    RefreshSettingsHealth {
        seq: u64,
    },
    TrimMemory {
        drop_prepared_statements: bool,
    },
}

#[derive(Debug, Clone)]
pub enum WorkerReply {
    Hydrated {
        seq: u64,
        payload: Box<HydratedStatePayload>,
    },
    CatalogueLoaded {
        seq: u64,
        result: Result<CatalogueSnapshot, String>,
    },
    SessionDetailLoaded {
        seq: u64,
        session_id: String,
        result: Result<Option<AssembledSessionDetail>, String>,
    },
    SubagentDetailLoaded {
        seq: u64,
        agent_id: String,
        result: Result<AssembledSessionDetail, String>,
    },
    FullToolInputLoaded {
        call_id: String,
        result: Result<Option<String>, String>,
    },
    FullToolResultLoaded {
        tool_use_id: String,
        result: Result<Option<String>, String>,
    },
    MemoriesLoaded {
        seq: u64,
        records: Result<Vec<MemoryRecord>, String>,
        selected_id: Option<String>,
        selected_body: ResolvedMemoryBody,
        caps: MemorySchemaCaps,
    },
    MemoryBodyResolved {
        seq: u64,
        memory_id: String,
        body: ResolvedMemoryBody,
    },
    RefreshChecked {
        seq: u64,
        outcome: Box<RefreshOutcome>,
    },
    SettingsHealthLoaded {
        seq: u64,
        health: IndexHealthSnapshot,
        pragmas: Option<PragmaSnapshot>,
        cache_used_bytes: i64,
    },
    MemoryTrimmed {
        cache_used_bytes: i64,
    },
}

/// Owns a single warm read-only WAL [`ObeliskStore`] connection on one thread (`Send + !Sync`).
pub struct WorkerEngine {
    paths: ObeliskPaths,
    open_config: StoreOpenConfig,
    store: Option<ObeliskStore>,
}

impl WorkerEngine {
    pub fn new(paths: ObeliskPaths) -> Self {
        Self {
            paths,
            open_config: StoreOpenConfig::default(),
            store: None,
        }
    }

    fn ensure_store(&mut self) -> Result<&mut ObeliskStore, StoreError> {
        if self.store.is_none() {
            let mut opened = ObeliskStore::open_with_paths(self.paths.clone(), self.open_config)?;
            // Seed change stamp baseline on initial open
            let _ = opened.has_external_changes();
            self.store = Some(opened);
        }
        Ok(self.store.as_mut().expect("store just opened"))
    }

    pub fn execute(&mut self, req: WorkerRequest) -> WorkerReply {
        match req {
            WorkerRequest::InitialHydrate {
                seq,
                catalogue_query,
                memory_scope,
                memory_search,
            } => {
                let payload = self.hydrate(
                    &catalogue_query,
                    None,
                    memory_scope,
                    memory_search.as_deref(),
                    None,
                );
                WorkerReply::Hydrated {
                    seq,
                    payload: Box::new(payload),
                }
            }
            WorkerRequest::QueryCatalogue { seq, query } => {
                let result = match self.ensure_store() {
                    Ok(store) => {
                        let res = store.load_catalogue(&query).map_err(|e| e.to_string());
                        store.trim_memory(false);
                        res
                    }
                    Err(StoreError::MissingDatabase(_)) => Ok(CatalogueSnapshot {
                        db_missing: true,
                        ..CatalogueSnapshot::default()
                    }),
                    Err(err) => Err(err.to_string()),
                };
                WorkerReply::CatalogueLoaded { seq, result }
            }
            WorkerRequest::LoadSessionDetail { seq, session_id } => {
                let result = match self.ensure_store() {
                    Ok(store) => {
                        let res = store
                            .load_session_detail(&session_id, PayloadPolicy::default())
                            .map_err(|e| e.to_string());
                        store.trim_memory(false);
                        res
                    }
                    Err(StoreError::MissingDatabase(_)) => Ok(None),
                    Err(err) => Err(err.to_string()),
                };
                WorkerReply::SessionDetailLoaded {
                    seq,
                    session_id,
                    result,
                }
            }
            WorkerRequest::LoadSubagentDetail { seq, agent_id } => {
                let result = match self.ensure_store() {
                    Ok(store) => {
                        let res = store
                            .load_subagent_detail(&agent_id, PayloadPolicy::default())
                            .map_err(|e| e.to_string());
                        store.trim_memory(false);
                        res
                    }
                    Err(err) => Err(err.to_string()),
                };
                WorkerReply::SubagentDetailLoaded {
                    seq,
                    agent_id,
                    result,
                }
            }
            WorkerRequest::LoadFullToolInput { call_id } => {
                let result = match self.ensure_store() {
                    Ok(store) => {
                        let res = store
                            .load_tool_call_full_input(&call_id)
                            .map_err(|e| e.to_string());
                        store.trim_memory(false);
                        res
                    }
                    Err(err) => Err(err.to_string()),
                };
                WorkerReply::FullToolInputLoaded { call_id, result }
            }
            WorkerRequest::LoadFullToolResult { tool_use_id } => {
                let result = match self.ensure_store() {
                    Ok(store) => {
                        let res = store
                            .load_tool_result_full_content(&tool_use_id)
                            .map_err(|e| e.to_string());
                        store.trim_memory(false);
                        res
                    }
                    Err(err) => Err(err.to_string()),
                };
                WorkerReply::FullToolResultLoaded {
                    tool_use_id,
                    result,
                }
            }
            WorkerRequest::QueryMemories {
                seq,
                scope,
                search,
                preferred_id,
            } => {
                let (records, caps) = match self.ensure_store() {
                    Ok(store) => {
                        let caps = store.memory_schema_caps();
                        let res = store
                            .list_memories(scope, search.as_deref())
                            .map_err(|e| e.to_string());
                        store.trim_memory(false);
                        (res, caps)
                    }
                    Err(StoreError::MissingDatabase(_)) => {
                        (Ok(Vec::new()), MemorySchemaCaps::default())
                    }
                    Err(err) => (Err(err.to_string()), MemorySchemaCaps::default()),
                };

                let (selected_id, selected_body) = match &records {
                    Ok(list) => select_and_resolve_memory(list, preferred_id.as_deref()),
                    Err(_) => (None, ResolvedMemoryBody::Empty),
                };

                WorkerReply::MemoriesLoaded {
                    seq,
                    records,
                    selected_id,
                    selected_body,
                    caps,
                }
            }
            WorkerRequest::ResolveMemoryBody { seq, record } => {
                let body = resolve_memory_body(&record);
                WorkerReply::MemoryBodyResolved {
                    seq,
                    memory_id: record.id,
                    body,
                }
            }
            WorkerRequest::CheckRefresh {
                seq,
                force,
                catalogue_query,
                active_session_id,
                active_subagent_id,
                memory_scope,
                memory_search,
                preferred_memory_id,
            } => {
                if force {
                    // Drop any stale handle so newly created/replaced WAL DB files reopen cleanly
                    if let Some(store) = &self.store {
                        store.trim_memory(true);
                    }
                    self.store = None;
                }
                let should_reload = if force {
                    true
                } else if self.store.is_none() {
                    self.paths.db_path.exists()
                } else if let Some(store) = self.store.as_mut() {
                    store.has_external_changes().unwrap_or(true)
                } else {
                    false
                };

                if !should_reload {
                    return WorkerReply::RefreshChecked {
                        seq,
                        outcome: Box::new(RefreshOutcome {
                            changed: false,
                            payload: None,
                            subagent_detail: None,
                        }),
                    };
                }

                let payload = self.hydrate(
                    &catalogue_query,
                    active_session_id.as_deref(),
                    memory_scope,
                    memory_search.as_deref(),
                    preferred_memory_id.as_deref(),
                );
                let subagent_detail = active_subagent_id.and_then(|agent_id| {
                    self.store
                        .as_ref()
                        .and_then(|st| {
                            st.load_subagent_detail(&agent_id, PayloadPolicy::default())
                                .ok()
                        })
                        .map(|detail| (agent_id, detail))
                });
                if let Some(st) = &self.store {
                    st.trim_memory(false);
                }

                WorkerReply::RefreshChecked {
                    seq,
                    outcome: Box::new(RefreshOutcome {
                        changed: true,
                        payload: Some(payload),
                        subagent_detail,
                    }),
                }
            }
            WorkerRequest::RefreshSettingsHealth { seq } => {
                let now_ms = current_epoch_ms();
                let fallback_paths = self.paths.clone();
                let (health, pragmas, cache_used_bytes) = match self.ensure_store() {
                    Ok(store) => {
                        let h = store.load_index_health(now_ms).unwrap_or_else(|_| {
                            load_index_health_for_paths(&fallback_paths, None, now_ms)
                        });
                        let p = store.pragma_snapshot().ok();
                        let used = store.cache_used_bytes();
                        (h, p, used)
                    }
                    Err(_) => (
                        load_index_health_for_paths(&fallback_paths, None, now_ms),
                        None,
                        0,
                    ),
                };
                WorkerReply::SettingsHealthLoaded {
                    seq,
                    health,
                    pragmas,
                    cache_used_bytes,
                }
            }
            WorkerRequest::TrimMemory {
                drop_prepared_statements,
            } => {
                let cache_used_bytes = if let Some(store) = &self.store {
                    store.trim_memory(drop_prepared_statements);
                    store.cache_used_bytes()
                } else {
                    0
                };
                WorkerReply::MemoryTrimmed { cache_used_bytes }
            }
        }
    }

    pub fn hydrate(
        &mut self,
        catalogue_query: &CatalogueQuery,
        preferred_session_id: Option<&str>,
        memory_scope: MemoryScope,
        memory_search: Option<&str>,
        preferred_memory_id: Option<&str>,
    ) -> HydratedStatePayload {
        let now_ms = current_epoch_ms();
        let fallback_paths = self.paths.clone();
        match self.ensure_store() {
            Ok(store) => {
                let mut error = None;
                let catalogue = match store.load_catalogue(catalogue_query) {
                    Ok(cat) => cat,
                    Err(err) => {
                        error = Some(err.to_string());
                        CatalogueSnapshot::default()
                    }
                };

                let chosen_session_id = preferred_session_id
                    .filter(|id| catalogue.sessions.iter().any(|s| s.id == *id))
                    .map(str::to_owned)
                    .or_else(|| catalogue.sessions.first().map(|s| s.id.clone()));

                let initial_detail = match chosen_session_id.as_deref() {
                    Some(id) => match store.load_session_detail(id, PayloadPolicy::default()) {
                        Ok(detail) => detail,
                        Err(err) => {
                            if error.is_none() {
                                error = Some(err.to_string());
                            }
                            None
                        }
                    },
                    None => None,
                };

                let memories = match store.list_memories(memory_scope, memory_search) {
                    Ok(list) => list,
                    Err(err) => {
                        if error.is_none() {
                            error = Some(err.to_string());
                        }
                        Vec::new()
                    }
                };

                let (selected_memory_id, selected_memory_body) =
                    select_and_resolve_memory(&memories, preferred_memory_id);

                let health = store
                    .load_index_health(now_ms)
                    .unwrap_or_else(|_| load_index_health_for_paths(&fallback_paths, None, now_ms));
                let pragmas = store.pragma_snapshot().ok();
                let memory_caps = store.memory_schema_caps();
                store.trim_memory(false);
                let cache_used_bytes = store.cache_used_bytes();

                HydratedStatePayload {
                    paths: self.paths.clone(),
                    catalogue,
                    selected_session_id: chosen_session_id,
                    initial_detail,
                    memories,
                    selected_memory_id,
                    selected_memory_body,
                    health,
                    pragmas,
                    memory_caps,
                    cache_used_bytes,
                    error,
                }
            }
            Err(StoreError::MissingDatabase(_)) => HydratedStatePayload {
                paths: self.paths.clone(),
                catalogue: CatalogueSnapshot {
                    db_missing: true,
                    ..CatalogueSnapshot::default()
                },
                selected_session_id: None,
                initial_detail: None,
                memories: Vec::new(),
                selected_memory_id: None,
                selected_memory_body: ResolvedMemoryBody::Empty,
                health: load_index_health_for_paths(&self.paths, None, now_ms),
                pragmas: None,
                memory_caps: MemorySchemaCaps::default(),
                cache_used_bytes: 0,
                error: None,
            },
            Err(err) => HydratedStatePayload {
                paths: self.paths.clone(),
                catalogue: CatalogueSnapshot::default(),
                selected_session_id: None,
                initial_detail: None,
                memories: Vec::new(),
                selected_memory_id: None,
                selected_memory_body: ResolvedMemoryBody::Empty,
                health: load_index_health_for_paths(&self.paths, None, now_ms),
                pragmas: None,
                memory_caps: MemorySchemaCaps::default(),
                cache_used_bytes: 0,
                error: Some(err.to_string()),
            },
        }
    }
}

fn select_and_resolve_memory(
    memories: &[MemoryRecord],
    preferred_id: Option<&str>,
) -> (Option<String>, ResolvedMemoryBody) {
    let chosen = preferred_id
        .and_then(|pid| memories.iter().find(|m| m.id == pid))
        .or_else(|| memories.first());
    match chosen {
        Some(mem) => (Some(mem.id.clone()), resolve_memory_body(mem)),
        None => (None, ResolvedMemoryBody::Empty),
    }
}

pub enum WorkerTransport {
    /// Before `App::on_ready` starts the background worker service (keeps Frame 1 zero-I/O).
    Deferred,
    /// Dedicated warm background SQLite worker spawned via [`rune::task::serve`].
    Async(Sender<WorkerRequest>),
    /// Synchronous fallback used when mounting isolated views without an [`rune::AppHandle`].
    Inline(Box<RefCell<WorkerEngine>>),
}

/// Spawns the dedicated warm SQLite worker thread via [`rune::task::serve`] and returns its channel.
pub fn spawn_sqlite_worker<F>(paths: ObeliskPaths, mut deliver: F) -> Sender<WorkerRequest>
where
    F: FnMut(WorkerReply) + Send + 'static,
{
    let (tx, rx) = mpsc::channel::<WorkerRequest>();
    let mut engine = WorkerEngine::new(paths);
    rune::task::serve("obelisk-sqlite", rx, move |req| {
        let reply = engine.execute(req);
        deliver(reply);
        ControlFlow::Continue(())
    })
    .expect("spawn obelisk-sqlite worker service");
    tx
}
