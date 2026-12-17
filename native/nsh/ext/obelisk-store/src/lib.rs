// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! `obelisk-store`: Native Shell (`nshm`) Rust extension crate for the Stage 1
//! Obelisk macOS-first viewer.
//!
//! Owns all SQLite WAL read-only connections, `messages_fts` / `memories_fts`
//! queries, ADR-0007 provider-independent session-detail assembly, diff
//! extraction, sync-ready memory resolution, Spotlight `.metadata_never_index`
//! management, async `obelisk --build` invocation, and zero-idle-CPU live file
//! watching.

pub mod catalogue;
pub mod db;
pub mod fixture;
pub mod memories;
pub mod paths;
pub mod session_detail;
pub mod settings;
pub mod types;
pub mod watcher;

use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use nsh_core::prelude::*;

pub use types::*;

/// Registers the `obelisk-store` exports for NSH TSX (`import { ObeliskStore, ObeliskFixture } from "obelisk-store"`).
#[native_module("obelisk-store")]
fn native(registry: &mut Registry) {
    registry
        .class::<ObeliskStore>()
        .module::<ObeliskFixture>();
}

/// Read-only WAL store and live directory watcher over an Obelisk SQLite index.
#[class]
pub struct ObeliskStore {
    paths: ResolvedPaths,
    custom_home: Option<String>,
    db: db::StoreDb,
    repo_cli_fallback: Option<PathBuf>,
}

#[class]
impl ObeliskStore {
    /// Opens an `ObeliskStore` for `home_override` (treated as `OBELISK_HOME` when non-empty)
    /// or the current process environment (`OBELISK_HOME`, `~/.obelisk`, `OBELISK_USE_XDG=1`).
    pub fn new(home_override: Option<String>) -> Result<Self, String> {
        let trimmed_override = home_override.filter(|value| !value.trim().is_empty());
        let resolved = match &trimmed_override {
            Some(home) => paths::resolve_with_home_override(home)?,
            None => paths::resolve_default_paths()?,
        };
        let store_db = db::StoreDb::new(PathBuf::from(&resolved.db_path));
        let repo_cli_fallback = settings::default_repo_cli_fallback();
        Ok(Self {
            paths: resolved,
            custom_home: trimmed_override,
            db: store_db,
            repo_cli_fallback,
        })
    }

    /// Resolved Obelisk storage paths for this store instance.
    pub fn paths(&self) -> ResolvedPaths {
        self.paths.clone()
    }

    /// Loads startup paths, pragma health, aggregate stats, filters, and the first catalogue page in one call.
    pub fn bootstrap(&mut self) -> Result<BootstrapSnapshot, String> {
        catalogue::query_bootstrap(&self.paths, &mut self.db)
    }

    /// Aggregate session, message, and memory counts.
    pub fn stats(&mut self) -> Result<StoreStats, String> {
        match self.db.connection()? {
            Some(conn) => catalogue::query_stats(conn),
            None => Ok(StoreStats::default()),
        }
    }

    /// Distinct indexed provider sources and session counts.
    pub fn sources(&mut self) -> Result<Vec<SourceSummary>, String> {
        match self.db.connection()? {
            Some(conn) => catalogue::query_sources(conn),
            None => Ok(Vec::new()),
        }
    }

    /// Distinct indexed projects filtered by optional `source`.
    pub fn projects(&mut self, source: Option<String>) -> Result<Vec<ProjectSummary>, String> {
        match self.db.connection()? {
            Some(conn) => catalogue::query_projects(conn, source.as_deref()),
            None => Ok(Vec::new()),
        }
    }

    /// Queries the Sessions catalogue with `messages_fts` search and source/project filters.
    pub fn catalogue(&mut self, opts: Option<CatalogueQuery>) -> Result<SessionCataloguePage, String> {
        let query = opts.unwrap_or_default();
        match self.db.connection()? {
            Some(conn) => catalogue::query_catalogue(conn, &query),
            None => Ok(SessionCataloguePage::default()),
        }
    }

    /// Assembles a session's canonical timeline strictly via ADR 0007 (zero provider branching).
    pub fn session_detail(&mut self, session_id: String) -> Result<SessionDetailView, String> {
        match self.db.connection()? {
            Some(conn) => session_detail::query_session_detail(conn, &session_id),
            None => Ok(SessionDetailView {
                session: None,
                messages: Vec::new(),
                workflows: Vec::new(),
                summaries: Vec::new(),
                subagents: Vec::new(),
            }),
        }
    }

    /// Assembles a subagent's canonical conversation timeline (`messages.agent_id == agent_id`).
    pub fn subagent_detail(
        &mut self,
        session_id: String,
        agent_id: String,
    ) -> Result<SubagentDetailView, String> {
        match self.db.connection()? {
            Some(conn) => session_detail::query_subagent_detail(conn, &session_id, &agent_id),
            None => Ok(SubagentDetailView {
                session_id,
                agent_id,
                agent_type: None,
                description: None,
                duration_ms: None,
                total_tokens: None,
                messages: Vec::new(),
            }),
        }
    }

    /// Fetches full untruncated text for a visible message UUID on demand.
    pub fn message_full_text(&mut self, uuid: String) -> Result<Option<String>, String> {
        match self.db.connection()? {
            Some(conn) => session_detail::query_message_full_text(conn, &uuid),
            None => Ok(None),
        }
    }

    /// Fetches full untruncated input JSON and result content for a tool call on demand.
    pub fn tool_call_full(
        &mut self,
        session_id: String,
        call_id: String,
    ) -> Result<Option<FullToolCallPayload>, String> {
        match self.db.connection()? {
            Some(conn) => session_detail::query_full_tool_call(conn, &session_id, &call_id),
            None => Ok(None),
        }
    }

    /// Queries sync-ready durable memories (`id`, `body`, `updated_at`, `deleted_at`, `content_hash`).
    pub fn memories(&mut self, opts: Option<MemoriesQuery>) -> Result<Vec<MemoryRecordView>, String> {
        let query = opts.unwrap_or_default();
        match self.db.connection()? {
            Some(conn) => memories::query_memories(conn, &query),
            None => Ok(Vec::new()),
        }
    }

    /// Queries a single sync-ready durable memory record by `id`.
    pub fn memory_detail(&mut self, id: String) -> Result<Option<MemoryRecordView>, String> {
        match self.db.connection()? {
            Some(conn) => memories::query_memory_by_id(conn, &id),
            None => Ok(None),
        }
    }

    /// Reads current Settings diagnostics (DB path, WAL pragmas, `.metadata_never_index`, CLI path).
    pub fn settings(&mut self) -> Result<SettingsSnapshot, String> {
        settings::read_settings_snapshot(
            &self.paths,
            &mut self.db,
            self.repo_cli_fallback.as_deref(),
        )
    }

    /// Creates or removes `<data_dir>/.metadata_never_index` to prevent macOS Spotlight WAL contention.
    pub fn set_metadata_never_index(&mut self, enabled: bool) -> Result<bool, String> {
        settings::set_metadata_never_index(&self.paths, enabled)
    }

    /// Runs `obelisk --build` off the UI thread and refreshes the store's connection state.
    pub async fn trigger_build(
        this: Instance<Self>,
        cli_override: Option<String>,
    ) -> Result<BuildRunResult, String> {
        let (paths, custom_home, fallback) = this.with(|store| {
            (
                store.paths.clone(),
                store.custom_home.clone(),
                store.repo_cli_fallback.clone(),
            )
        });
        let trimmed_cli = cli_override.filter(|value| !value.trim().is_empty());
        let result = blocking(move || match trimmed_cli {
            Some(cli) => settings::run_obelisk_build_with_cli(
                &paths,
                custom_home.as_deref(),
                Some(cli.as_str()),
                fallback.as_deref(),
            ),
            None => {
                settings::run_obelisk_build(&paths, custom_home.as_deref(), fallback.as_deref())
            }
        })
        .await
        .map_err(|err| format!("obelisk --build background task failed: {err}"))?;
        this.with_mut(|store| {
            store.db.invalidate();
        });
        Ok(result)
    }

    /// Starts an OS-native live watcher (`FSEvents` on macOS, `inotify` on Linux) over `data_dir` and `config_dir`.
    pub async fn watch(
        this: Instance<Self>,
        #[args(event)] listener: Callback<WatchEvent>,
    ) -> Result<Stop, String> {
        let paths = this.with(|store| store.paths.clone());
        let (handle, mut rx) = watcher::start_live_watcher(&paths)?;
        let active = Arc::new(AtomicBool::new(true));
        let loop_active = Arc::clone(&active);
        let store_ref = this.clone();

        spawn(async move {
            while let Some(event) = rx.recv().await {
                if !loop_active.load(Ordering::Relaxed) {
                    break;
                }
                store_ref.with_mut(|store| {
                    store.db.refresh_if_needed();
                });
                listener.post(event);
            }
        });

        Ok(Stop::new(move || {
            active.store(false, Ordering::Relaxed);
            handle.stop();
        }))
    }
}

/// Deterministic fixture and path helpers exported for headless NSH UI tests (`App.test.tsx`).
#[module]
pub struct ObeliskFixture;

#[module]
impl ObeliskFixture {
    /// Creates an isolated temporary `OBELISK_HOME` directory seeded with `schema.sql` in WAL mode.
    pub fn seed_temp_home() -> Result<String, String> {
        fixture::create_seeded_temp_home()
    }

    /// Appends a live session message to an existing seeded `OBELISK_HOME` to test live WAL watching.
    pub fn append_live_turn(
        home_dir: String,
        session_id: String,
        message_uuid: String,
        text: String,
    ) -> Result<(), String> {
        fixture::append_live_turn(std::path::Path::new(&home_dir), &session_id, &message_uuid, &text)
    }

    /// Installs a lightweight mock `obelisk` CLI script inside `home_dir` and returns its path.
    pub fn write_mock_cli(home_dir: String) -> Result<String, String> {
        fixture::write_mock_obelisk_cli(std::path::Path::new(&home_dir))
    }

    /// Removes a temporary fixture directory created by `seedTempHome`.
    pub fn cleanup_temp_home(home_dir: String) -> Result<(), String> {
        fixture::cleanup_seeded_temp_home(std::path::Path::new(&home_dir))
    }
}
