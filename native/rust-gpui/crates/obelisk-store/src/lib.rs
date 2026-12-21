// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

pub mod assembler;
pub mod db;
pub mod models;
pub mod ops;
pub mod paths;
pub mod watcher;

pub use assembler::{
    assemble_session_detail, assemble_subagent_detail, compute_line_diff, format_tool_arg_preview,
    format_tool_body, project_timeline_items,
};
pub use db::{ObeliskReadStore, StoreConfig, StoreError};
pub use models::*;
pub use ops::{
    ensure_metadata_never_index, metadata_never_index_path, reveal_path, trigger_obelisk_build,
};
pub use paths::{
    ObeliskPaths, ObeliskStorageLayout, ResolvePathsError, resolve_default_obelisk_paths,
    resolve_obelisk_paths, warn_legacy_storage_ignored,
};
pub use watcher::{WalWatchEvent, WalWatcherHandle, watch_obelisk_wal};

/// UI-free storage trait seam enabling Stage 2 APFS/VFS tuning or Turso Database benchmarks
/// without coupling the GPUI desktop client to `rusqlite` internals.
pub trait StorageEngine {
    fn pragma_diagnostics(&self) -> Result<PragmaDiagnostics, StoreError>;
    fn query_catalogue(&self, query: &CatalogueQuery) -> Result<CataloguePage, StoreError>;
    fn search_messages_fts(&self, query: &FtsSearchQuery) -> Result<Vec<FtsMessageHit>, StoreError>;
    fn list_projects(&self, source: &SourceFilter) -> Result<Vec<ProjectFacet>, StoreError>;
    fn list_sources(&self) -> Result<Vec<SourceStat>, StoreError>;
    fn load_session_detail(&self, session_id: &str) -> Result<SessionDetailSnapshot, StoreError>;
    fn load_subagent_detail(&self, agent_id: &str) -> Result<Vec<TimelineItem>, StoreError>;
    fn list_memories(&self, include_archived: bool) -> Result<Vec<MemoryRecord>, StoreError>;
    fn search_memories(&self, query: &str, include_archived: bool) -> Result<Vec<MemoryRecord>, StoreError>;
    fn store_stats(&self) -> Result<StoreStats, StoreError>;
}
