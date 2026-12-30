// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use rusqlite::OptionalExtension;
use rusqlite::functions::FunctionFlags;
use rusqlite::types::Value as SqlValue;
use thiserror::Error;

use crate::StorageEngine;
use crate::models::*;
use crate::paths::ObeliskPaths;

#[derive(Debug, Error)]
pub enum StoreError {
    #[error("Obelisk database not found at {0}; run `obelisk --build` to initialize the index")]
    DatabaseNotFound(PathBuf),
    #[error("SQLite error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("{0}")]
    InvalidQuery(String),
}

#[derive(Debug, Clone)]
pub struct StoreConfig {
    pub busy_timeout_ms: u32,
    pub cache_size_kib: i64,
    pub mmap_size_bytes: i64,
}

impl Default for StoreConfig {
    fn default() -> Self {
        Self {
            busy_timeout_ms: 250,
            cache_size_kib: -16_000,
            mmap_size_bytes: 64 * 1024 * 1024,
        }
    }
}

pub struct ObeliskReadStore {
    db_path: PathBuf,
    config: StoreConfig,
    conn: rusqlite::Connection,
    has_memory_body_col: bool,
    has_memory_updated_at_col: bool,
}

enum CatalogueSearchMode<'a> {
    None,
    ContainsAndFts {
        q_lower: &'a str,
        fts_expr: &'a str,
    },
    ContainsOnly {
        q_lower: &'a str,
    },
}

fn wal_path_for(db_path: &Path) -> PathBuf {
    let mut os = db_path.as_os_str().to_os_string();
    os.push("-wal");
    PathBuf::from(os)
}

fn fnv1a_64_hex(bytes: &[u8]) -> String {
    const FNV_OFFSET_BASIS: u64 = 0xcbf2_9ce4_8422_2325;
    const FNV_PRIME: u64 = 0x0000_0100_0000_01b3;
    let mut hash = FNV_OFFSET_BASIS;
    for &byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(FNV_PRIME);
    }
    format!("{hash:016x}")
}

fn inspect_memories_columns(conn: &rusqlite::Connection) -> (bool, bool) {
    let mut has_body = false;
    let mut has_updated_at = false;
    if let Ok(mut stmt) = conn.prepare("PRAGMA table_info(memories)")
        && let Ok(rows) = stmt.query_map([], |row| row.get::<_, String>(1))
    {
        for col_name in rows.flatten() {
            if col_name.eq_ignore_ascii_case("body") {
                has_body = true;
            } else if col_name.eq_ignore_ascii_case("updated_at") {
                has_updated_at = true;
            }
        }
    }
    (has_body, has_updated_at)
}

fn map_session_summary(row: &rusqlite::Row<'_>) -> rusqlite::Result<SessionSummary> {
    Ok(SessionSummary {
        id: row.get(0)?,
        title: row.get(1)?,
        project: row.get(2)?,
        project_path: row.get(3)?,
        started_at: row.get(4)?,
        ended_at: row.get(5)?,
        git_branch: row.get(6)?,
        version: row.get(7)?,
        message_count: row.get(8)?,
        jsonl_path: row.get(9)?,
        source: row.get(10)?,
    })
}

fn map_raw_message_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawMessageRow> {
    Ok(RawMessageRow {
        uuid: row.get(0)?,
        session_id: row.get(1)?,
        msg_type: row.get(2)?,
        role: row.get(3)?,
        parent_uuid: row.get(4)?,
        timestamp: row.get(5)?,
        text: row.get(6)?,
        content_type: row.get(7)?,
        is_meta: row.get::<_, i64>(8)? != 0,
        visibility: row.get(9)?,
        model: row.get(10)?,
        is_sidechain: row.get::<_, i64>(11)? != 0,
        agent_id: row.get(12)?,
        input_tokens: row.get(13)?,
        output_tokens: row.get(14)?,
        cwd: row.get(15)?,
        skill: row.get(16)?,
        turn_duration_ms: row.get(17)?,
        source: row.get(18)?,
    })
}

fn map_raw_tool_call_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawToolCallRow> {
    Ok(RawToolCallRow {
        id: row.get(0)?,
        message_uuid: row.get(1)?,
        session_id: row.get(2)?,
        name: row.get(3)?,
        presentation: row.get(4)?,
        input_json: row.get(5)?,
        file_path: row.get(6)?,
    })
}

fn map_raw_tool_result_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawToolResultRow> {
    Ok(RawToolResultRow {
        tool_use_id: row.get(0)?,
        message_uuid: row.get(1)?,
        session_id: row.get(2)?,
        content: row.get(3)?,
        file_path: row.get(4)?,
        is_error: row.get::<_, i64>(5)? != 0,
    })
}

fn map_raw_subagent_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawSubagentRow> {
    Ok(RawSubagentRow {
        agent_id: row.get(0)?,
        session_id: row.get(1)?,
        parent_tool_use_id: row.get(2)?,
        agent_type: row.get(3)?,
        description: row.get(4)?,
        duration_ms: row.get(5)?,
        total_tokens: row.get(6)?,
    })
}

fn map_raw_workflow_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawWorkflowRow> {
    Ok(RawWorkflowRow {
        run_id: row.get(0)?,
        session_id: row.get(1)?,
        parent_tool_use_id: row.get(2)?,
        task_id: row.get(3)?,
        script: row.get(4)?,
        result_json: row.get(5)?,
        timestamp: row.get(6)?,
        agent_count: row.get::<_, Option<i64>>(7)?.map(|n| n.max(0) as usize),
        duration_ms: row.get(8)?,
        total_tokens: row.get(9)?,
        status: row.get(10)?,
        workflow_name: row.get(11)?,
        agents: Vec::new(),
    })
}

fn map_raw_workflow_agent_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawWorkflowAgentRow> {
    Ok(RawWorkflowAgentRow {
        agent_id: row.get(0)?,
        run_id: row.get(1)?,
        session_id: row.get(2)?,
        agent_type: row.get(3)?,
        description: row.get(4)?,
        phase: row.get(5)?,
        label: row.get(6)?,
        model: row.get(7)?,
        state: row.get(8)?,
        duration_ms: row.get(9)?,
        tokens: row.get(10)?,
        tool_calls: row.get(11)?,
    })
}

impl ObeliskReadStore {
    pub fn open_read_only(db_path: impl AsRef<Path>) -> Result<Self, StoreError> {
        Self::open_with_config(db_path, StoreConfig::default())
    }

    pub fn open_with_config(
        db_path: impl AsRef<Path>,
        config: StoreConfig,
    ) -> Result<Self, StoreError> {
        let path = db_path.as_ref().to_path_buf();
        if !path.exists() {
            return Err(StoreError::DatabaseNotFound(path));
        }
        let conn = rusqlite::Connection::open_with_flags(
            &path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        conn.set_prepared_statement_cache_capacity(32);
        conn.execute_batch(&format!(
            "PRAGMA query_only = ON;\n\
             PRAGMA busy_timeout = {};\n\
             PRAGMA cache_size = {};\n\
             PRAGMA temp_store = MEMORY;\n\
             PRAGMA mmap_size = {};",
            config.busy_timeout_ms, config.cache_size_kib, config.mmap_size_bytes,
        ))?;

        conn.create_scalar_function(
            "catalogue_contains",
            4,
            FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
            |ctx| {
                let title: Option<String> = ctx.get(0)?;
                let project: Option<String> = ctx.get(1)?;
                let branch: Option<String> = ctx.get(2)?;
                let query: Option<String> = ctx.get(3)?;
                let Some(raw_query) = query else {
                    return Ok(0i64);
                };
                let needle = raw_query.to_lowercase();
                let matched = title
                    .as_deref()
                    .is_some_and(|s| s.to_lowercase().contains(&needle))
                    || project
                        .as_deref()
                        .is_some_and(|s| s.to_lowercase().contains(&needle))
                    || branch
                        .as_deref()
                        .is_some_and(|s| s.to_lowercase().contains(&needle));
                Ok(if matched { 1i64 } else { 0i64 })
            },
        )?;

        let (has_memory_body_col, has_memory_updated_at_col) = inspect_memories_columns(&conn);

        Ok(Self {
            db_path: path,
            config,
            conn,
            has_memory_body_col,
            has_memory_updated_at_col,
        })
    }

    pub fn db_path(&self) -> &Path {
        &self.db_path
    }

    pub fn config(&self) -> &StoreConfig {
        &self.config
    }

    pub fn connection(&self) -> &rusqlite::Connection {
        &self.conn
    }

    pub fn build_safe_fts_query(raw: &str, separator: &str) -> String {
        let mut tokens: Vec<String> = Vec::new();
        let mut current = String::new();
        for ch in raw.chars() {
            if ch.is_alphanumeric() {
                current.push(ch);
            } else if !current.is_empty() {
                tokens.push(format!("\"{current}\""));
                current.clear();
                if tokens.len() >= 12 {
                    break;
                }
            }
        }
        if tokens.len() < 12 && !current.is_empty() {
            tokens.push(format!("\"{current}\""));
        }
        tokens.join(separator)
    }

    pub fn settings_snapshot(&self, paths: &ObeliskPaths) -> Result<SettingsSnapshot, StoreError> {
        let marker = crate::ops::metadata_never_index_path(&paths.data_dir);
        let marker_present = marker.exists();
        let pragmas = self.pragma_diagnostics()?;
        let stats = self.store_stats()?;
        Ok(SettingsSnapshot {
            paths: paths.clone(),
            db_exists: self.db_path.exists(),
            metadata_never_index_path: marker,
            metadata_never_index_present: marker_present,
            pragmas: Some(pragmas),
            stats,
        })
    }

    pub fn settings_snapshot_without_db(paths: &ObeliskPaths) -> SettingsSnapshot {
        let marker = crate::ops::metadata_never_index_path(&paths.data_dir);
        let marker_present = marker.exists();
        let db_exists = paths.db_path.exists();
        let db_bytes = std::fs::metadata(&paths.db_path)
            .map(|m| m.len())
            .unwrap_or(0);
        let wal_path = wal_path_for(&paths.db_path);
        let wal_bytes = std::fs::metadata(&wal_path).map(|m| m.len()).unwrap_or(0);
        SettingsSnapshot {
            paths: paths.clone(),
            db_exists,
            metadata_never_index_path: marker,
            metadata_never_index_present: marker_present,
            pragmas: None,
            stats: StoreStats {
                db_bytes,
                wal_bytes,
                ..StoreStats::default()
            },
        }
    }

    fn run_catalogue_query(
        &self,
        query: &CatalogueQuery,
        search_mode: CatalogueSearchMode<'_>,
    ) -> Result<CataloguePage, rusqlite::Error> {
        let limit = query.limit.clamp(1, 200) as i64;
        let offset = query.offset as i64;
        let mut clauses: Vec<&'static str> = Vec::with_capacity(4);
        let mut params: Vec<SqlValue> = Vec::with_capacity(6);

        match &query.source {
            SourceFilter::All => {}
            SourceFilter::DefaultClaude => {
                clauses.push("COALESCE(s.source, 'claude') = 'claude'");
            }
            SourceFilter::Specific(src) => {
                clauses.push("COALESCE(s.source, 'claude') = ?");
                params.push(SqlValue::Text(src.clone()));
            }
        }

        if let Some(proj) = query.project.as_deref()
            && !proj.is_empty()
            && proj != "all"
        {
            clauses.push("s.project = ?");
            params.push(SqlValue::Text(proj.to_string()));
        }

        if query.quiet {
            clauses.push("(s.title IS NULL OR s.title = '')");
        } else {
            clauses.push("(s.title IS NOT NULL AND s.title != '')");
        }

        match search_mode {
            CatalogueSearchMode::None => {}
            CatalogueSearchMode::ContainsAndFts { q_lower, fts_expr } => {
                clauses.push(
                    "(catalogue_contains(s.title, s.project, s.git_branch, ?) = 1 \
                     OR s.id IN (\
                         SELECT mf.session_id \
                         FROM messages_fts mf \
                         JOIN messages m ON m.rowid = mf.rowid \
                         WHERE mf.text MATCH ? \
                           AND COALESCE(m.visibility, 'visible') = 'visible' \
                           AND COALESCE(m.is_meta, 0) = 0\
                     ))",
                );
                params.push(SqlValue::Text(q_lower.to_string()));
                params.push(SqlValue::Text(fts_expr.to_string()));
            }
            CatalogueSearchMode::ContainsOnly { q_lower } => {
                clauses.push("catalogue_contains(s.title, s.project, s.git_branch, ?) = 1");
                params.push(SqlValue::Text(q_lower.to_string()));
            }
        }

        let where_sql = clauses.join(" AND ");
        let count_sql = format!("SELECT COUNT(*) FROM sessions s WHERE {where_sql}");
        let total: i64 = self
            .conn
            .prepare_cached(&count_sql)?
            .query_row(rusqlite::params_from_iter(params.iter()), |row| row.get(0))?;

        let direction = if query.descending { "DESC" } else { "ASC" };
        let rows_sql = format!(
            "SELECT s.id, s.title, s.project, s.project_path, s.started_at, s.ended_at, \
                    s.git_branch, s.version, COALESCE(s.message_count, 0), \
                    s.jsonl_path, COALESCE(s.source, 'claude') \
             FROM sessions s \
             WHERE {where_sql} \
             ORDER BY COALESCE(s.ended_at, s.started_at) {direction}, s.id {direction} \
             LIMIT ? OFFSET ?"
        );
        params.push(SqlValue::Integer(limit));
        params.push(SqlValue::Integer(offset));

        let mut stmt = self.conn.prepare_cached(&rows_sql)?;
        let rows = stmt
            .query_map(rusqlite::params_from_iter(params.iter()), map_session_summary)?
            .collect::<Result<Vec<_>, _>>()?;

        Ok(CataloguePage {
            rows,
            total: total.max(0) as usize,
        })
    }

    fn run_fts_message_query(
        &self,
        query: &FtsSearchQuery,
        fts_expr: &str,
    ) -> Result<Vec<FtsMessageHit>, rusqlite::Error> {
        let snippet_tokens = i64::from(query.snippet_tokens.clamp(1, 64));
        let mut clauses: Vec<&'static str> = vec![
            "mf.text MATCH ?",
            "COALESCE(m.visibility, 'visible') = 'visible'",
        ];
        let mut params: Vec<SqlValue> = Vec::with_capacity(7);
        params.push(SqlValue::Integer(snippet_tokens));
        params.push(SqlValue::Text(fts_expr.to_string()));

        if !query.include_meta {
            clauses.push("COALESCE(m.is_meta, 0) = 0");
        }

        match &query.source {
            SourceFilter::All => {}
            SourceFilter::DefaultClaude => {
                clauses.push("COALESCE(m.source, s.source, 'claude') = 'claude'");
            }
            SourceFilter::Specific(src) => {
                clauses.push("COALESCE(m.source, s.source, 'claude') = ?");
                params.push(SqlValue::Text(src.clone()));
            }
        }

        if let Some(proj) = query.project.as_deref()
            && !proj.is_empty()
            && proj != "all"
        {
            clauses.push("s.project = ?");
            params.push(SqlValue::Text(proj.to_string()));
        }

        if let Some(sid) = query.session_id.as_deref()
            && !sid.is_empty()
        {
            clauses.push("mf.session_id = ?");
            params.push(SqlValue::Text(sid.to_string()));
        }

        params.push(SqlValue::Integer(query.limit as i64));
        let where_sql = clauses.join(" AND ");
        let sql = format!(
            "SELECT m.uuid, \
                    COALESCE(m.session_id, mf.session_id, ''), \
                    COALESCE(snippet(messages_fts, 2, '«', '»', '…', ?), ''), \
                    COALESCE(length(m.text), 0), \
                    m.role, \
                    m.content_type, \
                    COALESCE(m.is_meta, 0), \
                    m.timestamp, \
                    m.model, \
                    m.cwd, \
                    COALESCE(m.source, s.source, 'claude'), \
                    s.title, \
                    s.project, \
                    s.started_at, \
                    mf.rank \
             FROM messages_fts mf \
             JOIN messages m ON m.rowid = mf.rowid \
             LEFT JOIN sessions s ON s.id = m.session_id \
             WHERE {where_sql} \
             ORDER BY mf.rank \
             LIMIT ?"
        );

        let mut stmt = self.conn.prepare_cached(&sql)?;
        let hits = stmt
            .query_map(rusqlite::params_from_iter(params.iter()), |row| {
                Ok(FtsMessageHit {
                    uuid: row.get(0)?,
                    session_id: row.get(1)?,
                    snippet: row.get(2)?,
                    text_length: row.get::<_, i64>(3)?.max(0) as usize,
                    role: row.get(4)?,
                    content_type: row.get(5)?,
                    is_meta: row.get::<_, i64>(6)? != 0,
                    timestamp: row.get(7)?,
                    model: row.get(8)?,
                    cwd: row.get(9)?,
                    source: row.get(10)?,
                    session_title: row.get(11)?,
                    session_project: row.get(12)?,
                    session_started_at: row.get(13)?,
                    rank: row.get(14)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(hits)
    }

    fn derive_subagent_tokens(&self, agent_id: &str) -> Result<Option<i64>, StoreError> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT SUM(COALESCE(input_tokens, 0) + COALESCE(output_tokens, 0)), COUNT(*) \
             FROM messages \
             WHERE agent_id = ?1 AND (input_tokens IS NOT NULL OR output_tokens IS NOT NULL)",
        )?;
        let (sum, count): (Option<i64>, i64) =
            stmt.query_row([agent_id], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(if count > 0 { sum } else { None })
    }

    fn fill_subagent_tokens(
        &self,
        mut subagents: Vec<RawSubagentRow>,
    ) -> Result<Vec<RawSubagentRow>, StoreError> {
        for sa in &mut subagents {
            if sa.total_tokens.is_none() {
                sa.total_tokens = self.derive_subagent_tokens(&sa.agent_id)?;
            }
        }
        Ok(subagents)
    }

    fn populate_workflow_agents(
        &self,
        mut workflows: Vec<RawWorkflowRow>,
    ) -> Result<Vec<RawWorkflowRow>, StoreError> {
        if workflows.is_empty() {
            return Ok(workflows);
        }
        let mut agent_stmt = self.conn.prepare_cached(
            "SELECT agent_id, run_id, session_id, agent_type, description, \
                    phase, label, model, state, duration_ms, tokens, tool_calls \
             FROM workflow_agents \
             WHERE run_id = ?1 \
             ORDER BY rowid",
        )?;
        for wf in &mut workflows {
            let agents = agent_stmt
                .query_map([&wf.run_id], map_raw_workflow_agent_row)?
                .collect::<Result<Vec<_>, _>>()?;
            wf.agents = agents;
        }
        Ok(workflows)
    }

    fn query_memories_fts_ids(
        &self,
        fts_expr: &str,
        include_archived: bool,
    ) -> Result<HashSet<String>, rusqlite::Error> {
        let sql = if include_archived {
            "SELECT m.id \
             FROM memories_fts mf \
             JOIN memories m ON m.rowid = mf.rowid \
             WHERE memories_fts MATCH ?1"
        } else {
            "SELECT m.id \
             FROM memories_fts mf \
             JOIN memories m ON m.rowid = mf.rowid \
             WHERE memories_fts MATCH ?1 AND m.deleted_at IS NULL"
        };
        let mut stmt = self.conn.prepare_cached(sql)?;
        let ids = stmt
            .query_map([fts_expr], |row| row.get::<_, String>(0))?
            .collect::<Result<HashSet<_>, _>>()?;
        Ok(ids)
    }
}

impl StorageEngine for ObeliskReadStore {
    fn pragma_diagnostics(&self) -> Result<PragmaDiagnostics, StoreError> {
        let query_only: i64 = self
            .conn
            .prepare_cached("PRAGMA query_only")?
            .query_row([], |r| r.get(0))?;
        let journal_mode: String = self
            .conn
            .prepare_cached("PRAGMA journal_mode")?
            .query_row([], |r| r.get(0))?;
        let busy_timeout_ms: i64 = self
            .conn
            .prepare_cached("PRAGMA busy_timeout")?
            .query_row([], |r| r.get(0))?;
        let cache_size: i64 = self
            .conn
            .prepare_cached("PRAGMA cache_size")?
            .query_row([], |r| r.get(0))?;
        let temp_store: i64 = self
            .conn
            .prepare_cached("PRAGMA temp_store")?
            .query_row([], |r| r.get(0))?;
        let mmap_size: i64 = self
            .conn
            .prepare_cached("PRAGMA mmap_size")?
            .query_row([], |r| r.get(0))
            .optional()?
            .unwrap_or(0);

        Ok(PragmaDiagnostics {
            read_only: query_only != 0,
            journal_mode: journal_mode.to_lowercase(),
            busy_timeout_ms,
            cache_size,
            temp_store,
            mmap_size,
        })
    }

    fn query_catalogue(&self, query: &CatalogueQuery) -> Result<CataloguePage, StoreError> {
        match query.query.as_deref().map(str::trim).filter(|q| !q.is_empty()) {
            None => Ok(self.run_catalogue_query(query, CatalogueSearchMode::None)?),
            Some(trimmed) => {
                let q_lower = trimmed.to_lowercase();
                match self.run_catalogue_query(
                    query,
                    CatalogueSearchMode::ContainsAndFts {
                        q_lower: &q_lower,
                        fts_expr: trimmed,
                    },
                ) {
                    Ok(page) => Ok(page),
                    Err(_) => {
                        let safe = Self::build_safe_fts_query(trimmed, " ");
                        if safe.is_empty() {
                            Ok(self.run_catalogue_query(
                                query,
                                CatalogueSearchMode::ContainsOnly { q_lower: &q_lower },
                            )?)
                        } else {
                            Ok(self.run_catalogue_query(
                                query,
                                CatalogueSearchMode::ContainsAndFts {
                                    q_lower: &q_lower,
                                    fts_expr: &safe,
                                },
                            )?)
                        }
                    }
                }
            }
        }
    }

    fn search_messages_fts(&self, query: &FtsSearchQuery) -> Result<Vec<FtsMessageHit>, StoreError> {
        let trimmed = query.query.trim();
        if trimmed.is_empty() || query.limit == 0 {
            return Ok(Vec::new());
        }

        let mut hits = match self.run_fts_message_query(query, trimmed) {
            Ok(rows) => rows,
            Err(_) => {
                let safe = Self::build_safe_fts_query(trimmed, " ");
                if safe.is_empty() {
                    Vec::new()
                } else {
                    self.run_fts_message_query(query, &safe)?
                }
            }
        };

        if hits.is_empty() && query.fallback_or {
            let broad = Self::build_safe_fts_query(trimmed, " OR ");
            if !broad.is_empty() {
                hits = self.run_fts_message_query(query, &broad)?;
            }
        }

        Ok(hits)
    }

    fn list_projects(&self, source: &SourceFilter) -> Result<Vec<ProjectFacet>, StoreError> {
        let map_row = |row: &rusqlite::Row<'_>| {
            Ok(ProjectFacet {
                project: row.get(0)?,
                project_path: row.get(1)?,
                session_count: row.get::<_, i64>(2)?.max(0) as usize,
                last_active: row.get(3)?,
            })
        };

        match source {
            SourceFilter::All => {
                let mut stmt = self.conn.prepare_cached(
                    "SELECT project, MAX(project_path), COUNT(*) AS session_count, \
                            MAX(COALESCE(ended_at, started_at)) AS last_active \
                     FROM sessions \
                     WHERE project IS NOT NULL AND project != '' \
                     GROUP BY project \
                     ORDER BY last_active DESC, project ASC",
                )?;
                let facets = stmt
                    .query_map([], map_row)?
                    .collect::<Result<Vec<_>, _>>()?;
                Ok(facets)
            }
            SourceFilter::DefaultClaude => {
                let mut stmt = self.conn.prepare_cached(
                    "SELECT project, MAX(project_path), COUNT(*) AS session_count, \
                            MAX(COALESCE(ended_at, started_at)) AS last_active \
                     FROM sessions \
                     WHERE project IS NOT NULL AND project != '' \
                       AND COALESCE(source, 'claude') = 'claude' \
                     GROUP BY project \
                     ORDER BY last_active DESC, project ASC",
                )?;
                let facets = stmt
                    .query_map([], map_row)?
                    .collect::<Result<Vec<_>, _>>()?;
                Ok(facets)
            }
            SourceFilter::Specific(src) => {
                let mut stmt = self.conn.prepare_cached(
                    "SELECT project, MAX(project_path), COUNT(*) AS session_count, \
                            MAX(COALESCE(ended_at, started_at)) AS last_active \
                     FROM sessions \
                     WHERE project IS NOT NULL AND project != '' \
                       AND COALESCE(source, 'claude') = ?1 \
                     GROUP BY project \
                     ORDER BY last_active DESC, project ASC",
                )?;
                let facets = stmt
                    .query_map([src.as_str()], map_row)?
                    .collect::<Result<Vec<_>, _>>()?;
                Ok(facets)
            }
        }
    }

    fn list_sources(&self) -> Result<Vec<SourceStat>, StoreError> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT COALESCE(source, 'claude') AS src, \
                    COUNT(*), \
                    MAX(COALESCE(ended_at, started_at)) \
             FROM sessions \
             GROUP BY src \
             ORDER BY COUNT(*) DESC, src ASC",
        )?;
        let sources = stmt
            .query_map([], |row| {
                Ok(SourceStat {
                    source: row.get(0)?,
                    session_count: row.get::<_, i64>(1)?.max(0) as usize,
                    last_indexed: row.get(2)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(sources)
    }

    fn load_session_detail(&self, session_id: &str) -> Result<SessionDetailSnapshot, StoreError> {
        let session = self
            .conn
            .prepare_cached(
                "SELECT id, title, project, project_path, started_at, ended_at, \
                        git_branch, version, COALESCE(message_count, 0), \
                        jsonl_path, COALESCE(source, 'claude') \
                 FROM sessions \
                 WHERE id = ?1",
            )?
            .query_row([session_id], map_session_summary)
            .optional()?;

        let messages = self
            .conn
            .prepare_cached(
                "SELECT m.uuid, m.session_id, m.type, m.role, m.parent_uuid, m.timestamp, \
                        m.text, m.content_type, COALESCE(m.is_meta, 0), m.visibility, \
                        m.model, COALESCE(m.is_sidechain, 0), m.agent_id, \
                        m.input_tokens, m.output_tokens, m.cwd, m.skill, \
                        m.turn_duration_ms, m.source \
                 FROM messages m \
                 WHERE m.session_id = ?1 \
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id) \
                   AND COALESCE(m.visibility, 'visible') = 'visible' \
                 ORDER BY m.timestamp, m.uuid",
            )?
            .query_map([session_id], map_raw_message_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let tool_calls = self
            .conn
            .prepare_cached(
                "SELECT tc.id, COALESCE(tc.message_uuid, ''), tc.session_id, \
                        COALESCE(tc.name, ''), tc.presentation, tc.input_json, tc.file_path \
                 FROM messages m \
                 CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid \
                 WHERE m.session_id = ?1 \
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id) \
                   AND COALESCE(m.visibility, 'visible') = 'visible' \
                   AND tc.session_id = ?1 \
                 ORDER BY tc.rowid",
            )?
            .query_map([session_id], map_raw_tool_call_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let tool_results = self
            .conn
            .prepare_cached(
                "SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, \
                        tr.content, tr.file_path, COALESCE(tr.is_error, 0) \
                 FROM messages m \
                 CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid \
                 WHERE m.session_id = ?1 \
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id) \
                   AND COALESCE(m.visibility, 'visible') = 'visible' \
                   AND tr.session_id = ?1 \
                 ORDER BY tr.rowid",
            )?
            .query_map([session_id], map_raw_tool_result_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let raw_subagents = self
            .conn
            .prepare_cached(
                "SELECT agent_id, session_id, parent_tool_use_id, agent_type, \
                        description, duration_ms, total_tokens \
                 FROM subagents \
                 WHERE session_id = ?1 \
                 ORDER BY rowid",
            )?
            .query_map([session_id], map_raw_subagent_row)?
            .collect::<Result<Vec<_>, _>>()?;
        let subagents = self.fill_subagent_tokens(raw_subagents)?;

        let raw_workflows = self
            .conn
            .prepare_cached(
                "SELECT run_id, session_id, parent_tool_use_id, task_id, script, \
                        result_json, timestamp, agent_count, duration_ms, \
                        total_tokens, status, workflow_name \
                 FROM workflows \
                 WHERE session_id = ?1 \
                 ORDER BY rowid",
            )?
            .query_map([session_id], map_raw_workflow_row)?
            .collect::<Result<Vec<_>, _>>()?;
        let workflows = self.populate_workflow_agents(raw_workflows)?;

        let summaries = self
            .conn
            .prepare_cached(
                "SELECT id, session_id, timestamp, source, content, visibility, \
                        input_tokens, output_tokens \
                 FROM summaries \
                 WHERE session_id = ?1 AND COALESCE(visibility, 'visible') = 'visible' \
                 ORDER BY rowid",
            )?
            .query_map([session_id], |row| {
                Ok(RawSummaryRow {
                    id: row.get(0)?,
                    session_id: row.get(1)?,
                    timestamp: row.get(2)?,
                    source: row.get(3)?,
                    content: row.get(4)?,
                    visibility: row.get(5)?,
                    input_tokens: row.get(6)?,
                    output_tokens: row.get(7)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;

        let rows = SessionDetailRows {
            session,
            messages,
            tool_calls,
            tool_results,
            subagents,
            workflows,
            summaries,
        };
        Ok(crate::assembler::assemble_session_detail(rows))
    }

    fn load_subagent_detail(&self, agent_id: &str) -> Result<Vec<TimelineItem>, StoreError> {
        let messages = self
            .conn
            .prepare_cached(
                "SELECT m.uuid, m.session_id, m.type, m.role, m.parent_uuid, m.timestamp, \
                        m.text, m.content_type, COALESCE(m.is_meta, 0), m.visibility, \
                        m.model, COALESCE(m.is_sidechain, 0), m.agent_id, \
                        m.input_tokens, m.output_tokens, m.cwd, m.skill, \
                        m.turn_duration_ms, m.source \
                 FROM messages m \
                 WHERE m.agent_id = ?1 AND COALESCE(m.visibility, 'visible') = 'visible' \
                 ORDER BY m.timestamp, m.uuid",
            )?
            .query_map([agent_id], map_raw_message_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let tool_calls = self
            .conn
            .prepare_cached(
                "SELECT tc.id, COALESCE(tc.message_uuid, ''), tc.session_id, \
                        COALESCE(tc.name, ''), tc.presentation, tc.input_json, tc.file_path \
                 FROM tool_calls tc \
                 JOIN messages m ON m.uuid = tc.message_uuid \
                 WHERE m.agent_id = ?1 AND COALESCE(m.visibility, 'visible') = 'visible' \
                 ORDER BY tc.rowid",
            )?
            .query_map([agent_id], map_raw_tool_call_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let tool_results = self
            .conn
            .prepare_cached(
                "SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, \
                        tr.content, tr.file_path, COALESCE(tr.is_error, 0) \
                 FROM tool_results tr \
                 JOIN messages m ON m.uuid = tr.message_uuid \
                 WHERE m.agent_id = ?1 AND COALESCE(m.visibility, 'visible') = 'visible' \
                 ORDER BY tr.rowid",
            )?
            .query_map([agent_id], map_raw_tool_result_row)?
            .collect::<Result<Vec<_>, _>>()?;

        let raw_subagents = self
            .conn
            .prepare_cached(
                "SELECT agent_id, session_id, parent_tool_use_id, agent_type, \
                        description, duration_ms, total_tokens \
                 FROM subagents \
                 WHERE session_id IN (SELECT DISTINCT session_id FROM messages WHERE agent_id = ?1) \
                 ORDER BY rowid",
            )?
            .query_map([agent_id], map_raw_subagent_row)?
            .collect::<Result<Vec<_>, _>>()?;
        let subagents = self.fill_subagent_tokens(raw_subagents)?;

        let raw_workflows = self
            .conn
            .prepare_cached(
                "SELECT run_id, session_id, parent_tool_use_id, task_id, script, \
                        result_json, timestamp, agent_count, duration_ms, \
                        total_tokens, status, workflow_name \
                 FROM workflows \
                 WHERE session_id IN (SELECT DISTINCT session_id FROM messages WHERE agent_id = ?1) \
                 ORDER BY rowid",
            )?
            .query_map([agent_id], map_raw_workflow_row)?
            .collect::<Result<Vec<_>, _>>()?;
        let workflows = self.populate_workflow_agents(raw_workflows)?;

        Ok(crate::assembler::assemble_subagent_detail(
            messages,
            tool_calls,
            tool_results,
            subagents,
            workflows,
        ))
    }

    fn list_memories(&self, include_archived: bool) -> Result<Vec<MemoryRecord>, StoreError> {
        let body_expr = if self.has_memory_body_col {
            "m.body"
        } else {
            "NULL"
        };
        let updated_at_expr = if self.has_memory_updated_at_col {
            "m.updated_at"
        } else {
            "NULL"
        };
        let where_sql = if include_archived {
            ""
        } else {
            "WHERE m.deleted_at IS NULL "
        };
        let sql = format!(
            "SELECT m.id, m.session_id, s.title, m.project, \
                    m.message_start, m.message_end, m.path, m.anchors, \
                    m.summary, m.created_at, m.deleted_at, m.deleted_reason, \
                    {body_expr}, {updated_at_expr} \
             FROM memories m \
             LEFT JOIN sessions s ON s.id = m.session_id \
             {where_sql}\
             ORDER BY COALESCE(m.created_at, '') DESC, m.id DESC"
        );

        let mut stmt = self.conn.prepare_cached(&sql)?;
        let raw_rows = stmt
            .query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, Option<String>>(1)?,
                    row.get::<_, Option<String>>(2)?,
                    row.get::<_, Option<String>>(3)?,
                    row.get::<_, Option<String>>(4)?,
                    row.get::<_, Option<String>>(5)?,
                    row.get::<_, Option<String>>(6)?,
                    row.get::<_, Option<String>>(7)?,
                    row.get::<_, Option<String>>(8)?,
                    row.get::<_, Option<String>>(9)?,
                    row.get::<_, Option<String>>(10)?,
                    row.get::<_, Option<String>>(11)?,
                    row.get::<_, Option<String>>(12)?,
                    row.get::<_, Option<String>>(13)?,
                ))
            })?
            .collect::<Result<Vec<_>, _>>()?;

        let mut records = Vec::with_capacity(raw_rows.len());
        for (
            id,
            session_id,
            session_title,
            project,
            message_start,
            message_end,
            path,
            anchors,
            summary,
            created_at,
            deleted_at,
            deleted_reason,
            inline_body,
            inline_updated_at,
        ) in raw_rows
        {
            let (body, body_source) = match inline_body {
                Some(b) if !b.is_empty() => (b, MemoryBodySource::InlineColumn),
                _ => match path
                    .as_deref()
                    .filter(|p| !p.is_empty())
                    .and_then(|p| std::fs::read_to_string(p).ok())
                {
                    Some(file_text) => (file_text, MemoryBodySource::LocalFile),
                    None => (
                        summary.clone().unwrap_or_default(),
                        MemoryBodySource::SummaryFallback,
                    ),
                },
            };

            let updated_at = match inline_updated_at {
                Some(u) if !u.is_empty() => u,
                _ => deleted_at
                    .clone()
                    .filter(|s| !s.is_empty())
                    .or_else(|| created_at.clone().filter(|s| !s.is_empty()))
                    .unwrap_or_default(),
            };

            let content_hash = fnv1a_64_hex(body.as_bytes());

            records.push(MemoryRecord {
                id,
                body,
                body_source,
                updated_at,
                deleted_at,
                deleted_reason,
                content_hash,
                session_id,
                session_title,
                project,
                message_start,
                message_end,
                path,
                anchors,
                summary,
                created_at,
            });
        }

        Ok(records)
    }

    fn search_memories(
        &self,
        query: &str,
        include_archived: bool,
    ) -> Result<Vec<MemoryRecord>, StoreError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return self.list_memories(include_archived);
        }

        let all_records = self.list_memories(include_archived)?;
        if all_records.is_empty() {
            return Ok(all_records);
        }

        let mut fts_ids = match self.query_memories_fts_ids(trimmed, include_archived) {
            Ok(ids) => ids,
            Err(_) => {
                let safe = Self::build_safe_fts_query(trimmed, " ");
                if safe.is_empty() {
                    HashSet::new()
                } else {
                    self.query_memories_fts_ids(&safe, include_archived)
                        .unwrap_or_default()
                }
            }
        };

        if fts_ids.is_empty() {
            let broad = Self::build_safe_fts_query(trimmed, " OR ");
            if !broad.is_empty() {
                fts_ids = self
                    .query_memories_fts_ids(&broad, include_archived)
                    .unwrap_or_default();
            }
        }

        let needle = trimmed.to_lowercase();
        let matched = all_records
            .into_iter()
            .filter(|rec| {
                fts_ids.contains(&rec.id)
                    || rec
                        .path
                        .as_deref()
                        .is_some_and(|p| p.to_lowercase().contains(&needle))
                    || rec
                        .summary
                        .as_deref()
                        .is_some_and(|s| s.to_lowercase().contains(&needle))
                    || rec.body.to_lowercase().contains(&needle)
            })
            .collect();

        Ok(matched)
    }

    fn store_stats(&self) -> Result<StoreStats, StoreError> {
        let (total_sessions, titled_sessions, quiet_sessions): (i64, i64, i64) = self
            .conn
            .prepare_cached(
                "SELECT \
                     COUNT(*), \
                     COALESCE(SUM(CASE WHEN title IS NOT NULL AND title != '' THEN 1 ELSE 0 END), 0), \
                     COALESCE(SUM(CASE WHEN title IS NULL OR title = '' THEN 1 ELSE 0 END), 0) \
                 FROM sessions",
            )?
            .query_row([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;

        let (active_memories, archived_memories): (i64, i64) = self
            .conn
            .prepare_cached(
                "SELECT \
                     COALESCE(SUM(CASE WHEN deleted_at IS NULL THEN 1 ELSE 0 END), 0), \
                     COALESCE(SUM(CASE WHEN deleted_at IS NOT NULL THEN 1 ELSE 0 END), 0) \
                 FROM memories",
            )?
            .query_row([], |row| Ok((row.get(0)?, row.get(1)?)))?;

        let sources = self.list_sources()?;
        let db_bytes = std::fs::metadata(&self.db_path)?.len();
        let wal_path = wal_path_for(&self.db_path);
        let wal_bytes = std::fs::metadata(&wal_path).map(|m| m.len()).unwrap_or(0);

        Ok(StoreStats {
            total_sessions: total_sessions.max(0) as usize,
            titled_sessions: titled_sessions.max(0) as usize,
            quiet_sessions: quiet_sessions.max(0) as usize,
            active_memories: active_memories.max(0) as usize,
            archived_memories: archived_memories.max(0) as usize,
            sources,
            db_bytes,
            wal_bytes,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use crate::paths::resolve_obelisk_paths;

    const CORE_SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

    fn create_seeded_db() -> (tempfile::TempDir, PathBuf) {
        let temp_dir = tempfile::tempdir().expect("tempdir");
        let db_path = temp_dir.path().join("obelisk.sqlite");
        let writer = rusqlite::Connection::open(&db_path).expect("open writer");
        writer
            .execute_batch("PRAGMA journal_mode = WAL;")
            .expect("enable WAL");
        writer
            .execute_batch(CORE_SCHEMA_SQL)
            .expect("apply schema.sql");

        // Sessions across sources, projects, titled & quiet
        writer
            .execute(
                "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                rusqlite::params![
                    "sess-1",
                    "Fix OAuth token refresh",
                    "obelisk",
                    "/repo/obelisk",
                    "2026-03-01T10:00:00.000Z",
                    "2026-03-01T10:15:00.000Z",
                    "feat/oauth_100%",
                    "1.0.0",
                    3i64,
                    "/logs/sess-1.jsonl",
                    Option::<String>::None, // default claude via NULL
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                rusqlite::params![
                    "sess-2",
                    "GPUI virtual list rendering",
                    "obelisk",
                    "/repo/obelisk",
                    "2026-03-02T09:00:00.000Z",
                    "2026-03-02T09:30:00.000Z",
                    "main",
                    "1.1.0",
                    2i64,
                    "/logs/sess-2.jsonl",
                    "codex",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                rusqlite::params![
                    "sess-quiet",
                    "",
                    "other-proj",
                    "/repo/other",
                    "2026-03-03T08:00:00.000Z",
                    Option::<String>::None,
                    "dev",
                    "1.0.0",
                    1i64,
                    "/logs/sess-quiet.jsonl",
                    "claude",
                ],
            )
            .unwrap();

        // Messages (visible main timeline, meta, hidden, sidechain subagent)
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens, cwd, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)",
                rusqlite::params![
                    "msg-1",
                    "sess-1",
                    "user",
                    "user",
                    Option::<String>::None,
                    "2026-03-01T10:00:01.000Z",
                    "Investigate sqlite wal checkpoint contention in err:404 handler",
                    "text",
                    0i64,
                    "visible",
                    Option::<String>::None,
                    0i64,
                    Option::<String>::None,
                    100i64,
                    0i64,
                    "/repo/obelisk",
                    "claude",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens, cwd, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)",
                rusqlite::params![
                    "msg-meta",
                    "sess-1",
                    "user",
                    "user",
                    "msg-1",
                    "2026-03-01T10:01:00.000Z",
                    "secretmetaonlytoken harness instruction",
                    "text",
                    1i64,
                    "visible",
                    Option::<String>::None,
                    0i64,
                    Option::<String>::None,
                    10i64,
                    0i64,
                    "/repo/obelisk",
                    "claude",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens, cwd, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)",
                rusqlite::params![
                    "msg-hidden",
                    "sess-1",
                    "assistant",
                    "assistant",
                    "msg-1",
                    "2026-03-01T10:02:00.000Z",
                    "invisiblehiddentoken should never surface",
                    "text",
                    0i64,
                    "hidden",
                    "claude-sonnet",
                    0i64,
                    Option::<String>::None,
                    50i64,
                    50i64,
                    "/repo/obelisk",
                    "claude",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens, cwd, source) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)",
                rusqlite::params![
                    "msg-2",
                    "sess-2",
                    "assistant",
                    "assistant",
                    Option::<String>::None,
                    "2026-03-02T09:05:00.000Z",
                    "Implemented uniform_list virtual scrolling with zero layout thrash",
                    "tool_use",
                    0i64,
                    "visible",
                    "gpt-5",
                    0i64,
                    "sess-2", // agent_id == session_id stays on main timeline
                    200i64,
                    300i64,
                    "/repo/obelisk",
                    "codex",
                ],
            )
            .unwrap();

        // Sidechain subagent messages for token derivation
        writer
            .execute(
                "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                rusqlite::params![
                    "agent-derived",
                    "sess-2",
                    "tc-1",
                    "explorer",
                    "Inspect crate boundaries",
                    1200i64,
                    Option::<i64>::None,
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                rusqlite::params![
                    "agent-empty",
                    "sess-2",
                    Option::<String>::None,
                    "verifier",
                    "No usage rows",
                    100i64,
                    Option::<i64>::None,
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, input_tokens, output_tokens, source) \
                 VALUES (?1, ?2, 'assistant', 'assistant', '2026-03-02T09:06:00.000Z', 'Subagent output', 'text', 0, 'visible', 1, 'agent-derived', 120, 80, 'codex')",
                rusqlite::params!["msg-sub-1", "sess-2"],
            )
            .unwrap();

        // Tool calls & results & workflow & summary
        writer
            .execute(
                "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path) \
                 VALUES ('tc-1', 'msg-2', 'sess-2', 'Task', 'default', '{\"prompt\":\"inspect\"}', NULL)",
                [],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error) \
                 VALUES ('tc-1', 'msg-2', 'sess-2', 'Completed inspection', NULL, 0)",
                [],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO workflows (run_id, session_id, parent_tool_use_id, agent_count, duration_ms, total_tokens, status, workflow_name) \
                 VALUES ('wf-1', 'sess-2', 'tc-1', 1, 900, 200, 'completed', 'audit')",
                [],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO workflow_agents (agent_id, run_id, session_id, phase, label, state, duration_ms, tokens) \
                 VALUES ('wa-1', 'wf-1', 'sess-2', 'verify', 'auditor', 'done', 900, 200)",
                [],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens) \
                 VALUES ('sum-1', 'sess-2', '2026-03-02T09:30:00.000Z', 'codex', 'Summary of GPUI work', 'visible', 50, 25)",
                [],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility) \
                 VALUES ('sum-hidden', 'sess-2', '2026-03-02T09:31:00.000Z', 'codex', 'Hidden summary', 'hidden')",
                [],
            )
            .unwrap();

        // Stage 1 memories (one backed by local file, one missing file -> summary fallback, one archived)
        let mem_file = temp_dir.path().join("wal-tuning.md");
        std::fs::write(
            &mem_file,
            "# WAL Tuning\nAlways set query_only = ON and mmap_size = 64MiB.\n",
        )
        .unwrap();

        writer
            .execute(
                "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, deleted_reason) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL, NULL)",
                rusqlite::params![
                    "mem-active-file",
                    "sess-1",
                    "obelisk",
                    mem_file.to_string_lossy().as_ref(),
                    "SQLite read-only pragma configuration",
                    "2026-03-02T12:00:00.000Z",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, deleted_reason) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL, NULL)",
                rusqlite::params![
                    "mem-active-fallback",
                    "sess-2",
                    "obelisk",
                    "/nonexistent/missing-memory.md",
                    "GPUI uniform_list virtualization contract",
                    "2026-03-01T12:00:00.000Z",
                ],
            )
            .unwrap();
        writer
            .execute(
                "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, deleted_reason) \
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                rusqlite::params![
                    "mem-archived",
                    "sess-1",
                    "obelisk",
                    "/nonexistent/old.md",
                    "Deprecated polling timer note",
                    "2026-02-20T12:00:00.000Z",
                    "2026-03-03T15:00:00.000Z",
                    "Superseded by FSEvents watcher",
                ],
            )
            .unwrap();

        (temp_dir, db_path)
    }

    #[test]
    fn missing_database_returns_not_found_without_creating_file() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("does-not-exist.sqlite");
        let err = match ObeliskReadStore::open_read_only(&missing) {
            Ok(_) => panic!("missing db must fail"),
            Err(err) => err,
        };
        assert!(matches!(err, StoreError::DatabaseNotFound(ref p) if p == &missing));
        assert!(!missing.exists());
    }

    #[test]
    fn open_read_only_tolerates_uninitialized_db_without_memories_table() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("empty.sqlite");
        let writer = rusqlite::Connection::open(&db_path).unwrap();
        writer
            .execute_batch("CREATE TABLE placeholder (id INTEGER PRIMARY KEY);")
            .unwrap();
        drop(writer);

        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();
        assert!(!store.has_memory_body_col);
        assert!(!store.has_memory_updated_at_col);
        let diag = store.pragma_diagnostics().unwrap();
        assert!(diag.read_only);
    }

    #[test]
    fn fnv1a_64_matches_canonical_reference_vectors() {
        assert_eq!(fnv1a_64_hex(b""), "cbf29ce484222325");
        assert_eq!(fnv1a_64_hex(b"a"), "af63dc4c8601ec8c");
        assert_eq!(fnv1a_64_hex(b"foobar"), "85944171f73967e8");
    }

    #[test]
    fn pragmas_are_live_and_connection_rejects_writes() {
        let (_dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();
        let diag = store.pragma_diagnostics().unwrap();
        assert!(diag.read_only);
        assert_eq!(diag.journal_mode, "wal");
        assert_eq!(diag.busy_timeout_ms, 250);
        assert_eq!(diag.cache_size, -16_000);
        assert_eq!(diag.temp_store, 2);
        assert_eq!(diag.mmap_size, 64 * 1024 * 1024);

        let write_attempt = store.connection().execute("DELETE FROM sessions", []);
        assert!(write_attempt.is_err());
    }

    #[test]
    fn concurrent_writer_commits_and_checkpoints_while_read_store_holds_cached_statements() {
        let (_dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        // Populate prepared statement cache across queries
        let before = store.query_catalogue(&CatalogueQuery::default()).unwrap();
        assert_eq!(before.total, 2);
        let _ = store.pragma_diagnostics().unwrap();
        let _ = store.store_stats().unwrap();

        // Concurrent CLI writer must acquire BEGIN IMMEDIATE, commit, and passive-checkpoint without SQLITE_BUSY
        let writer = rusqlite::Connection::open(&db_path).unwrap();
        writer
            .execute_batch(
                "BEGIN IMMEDIATE;\n\
                 INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source) \
                 VALUES ('sess-live', 'Live WAL commit session', 'obelisk', '2026-03-04T00:00:00.000Z', '2026-03-04T00:05:00.000Z', 1, 'claude');\n\
                 INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source) \
                 VALUES ('msg-live', 'sess-live', 'user', 'user', '2026-03-04T00:00:01.000Z', 'writer.lock.sqlite live update', 'text', 0, 'visible', 'claude');\n\
                 COMMIT;\n\
                 PRAGMA wal_checkpoint(PASSIVE);",
            )
            .unwrap();

        let after = store.query_catalogue(&CatalogueQuery::default()).unwrap();
        assert_eq!(after.total, 3);
        assert_eq!(after.rows[0].id, "sess-live");
    }

    #[test]
    fn build_safe_fts_query_caps_at_12_unicode_alphanumeric_tokens() {
        assert_eq!(ObeliskReadStore::build_safe_fts_query("   --- ??? ", " "), "");
        assert_eq!(
            ObeliskReadStore::build_safe_fts_query("err:404 foo-bar \"baz\"*", " "),
            "\"err\" \"404\" \"foo\" \"bar\" \"baz\""
        );
        assert_eq!(
            ObeliskReadStore::build_safe_fts_query("café naïve Ωμέγα", " OR "),
            "\"café\" OR \"naïve\" OR \"Ωμέγα\""
        );
        let thirteen = "t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13";
        let built = ObeliskReadStore::build_safe_fts_query(thirteen, " ");
        assert_eq!(built.split_whitespace().count(), 12);
        assert!(built.ends_with("\"t12\""));
    }

    #[test]
    fn query_catalogue_filters_sources_projects_quiet_and_handles_fts_syntax_errors() {
        let (_dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        // Default query: all sources, non-quiet, descending
        let page = store.query_catalogue(&CatalogueQuery::default()).unwrap();
        assert_eq!(page.total, 2);
        assert_eq!(page.rows[0].id, "sess-2");
        assert_eq!(page.rows[1].id, "sess-1");

        // Ascending order & limit clamping
        let asc = store
            .query_catalogue(&CatalogueQuery {
                descending: false,
                limit: 0, // clamps to 1
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(asc.total, 2);
        assert_eq!(asc.rows.len(), 1);
        assert_eq!(asc.rows[0].id, "sess-1");

        // DefaultClaude matches NULL source on sess-1
        let claude_only = store
            .query_catalogue(&CatalogueQuery {
                source: SourceFilter::DefaultClaude,
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(claude_only.total, 1);
        assert_eq!(claude_only.rows[0].id, "sess-1");

        // Quiet sessions
        let quiet_page = store
            .query_catalogue(&CatalogueQuery {
                quiet: true,
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(quiet_page.total, 1);
        assert_eq!(quiet_page.rows[0].id, "sess-quiet");

        // Literal % in git_branch matched via catalogue_contains without FTS crash
        let pct_hit = store
            .query_catalogue(&CatalogueQuery {
                query: Some("100%".into()),
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(pct_hit.total, 1);
        assert_eq!(pct_hit.rows[0].id, "sess-1");

        // FTS syntax-breaking query ("err:404") matches message text via safe FTS fallback!
        let fts_fallback_hit = store
            .query_catalogue(&CatalogueQuery {
                query: Some("err:404".into()),
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(fts_fallback_hit.total, 1);
        assert_eq!(fts_fallback_hit.rows[0].id, "sess-1");

        // Meta and hidden messages must not match catalogue FTS search
        let meta_search = store
            .query_catalogue(&CatalogueQuery {
                query: Some("secretmetaonlytoken".into()),
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(meta_search.total, 0);

        let hidden_search = store
            .query_catalogue(&CatalogueQuery {
                query: Some("invisiblehiddentoken".into()),
                ..CatalogueQuery::default()
            })
            .unwrap();
        assert_eq!(hidden_search.total, 0);
    }

    #[test]
    fn search_messages_fts_supports_snippets_meta_toggle_and_or_fallback() {
        let (_dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        assert!(
            store
                .search_messages_fts(&FtsSearchQuery {
                    query: "   ".into(),
                    ..FtsSearchQuery::default()
                })
                .unwrap()
                .is_empty()
        );

        // Punctuation/column-like token falls back cleanly and highlights with « »
        let hits = store
            .search_messages_fts(&FtsSearchQuery {
                query: "err:404".into(),
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].uuid, "msg-1");
        assert!(hits[0].snippet.contains('«') && hits[0].snippet.contains('»'));
        assert!(hits[0].text_length > 20);

        // Meta message excluded by default, included when include_meta = true
        let meta_default = store
            .search_messages_fts(&FtsSearchQuery {
                query: "secretmetaonlytoken".into(),
                include_meta: false,
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert!(meta_default.is_empty());

        let meta_included = store
            .search_messages_fts(&FtsSearchQuery {
                query: "secretmetaonlytoken".into(),
                include_meta: true,
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert_eq!(meta_included.len(), 1);
        assert!(meta_included[0].is_meta);

        // Hidden message never returned even with include_meta = true
        let hidden = store
            .search_messages_fts(&FtsSearchQuery {
                query: "invisiblehiddentoken".into(),
                include_meta: true,
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert!(hidden.is_empty());

        // Fallback OR: one matching token + one absent token
        let no_or = store
            .search_messages_fts(&FtsSearchQuery {
                query: "checkpoint nonexistenttokenxyz".into(),
                fallback_or: false,
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert!(no_or.is_empty());

        let with_or = store
            .search_messages_fts(&FtsSearchQuery {
                query: "checkpoint nonexistenttokenxyz".into(),
                fallback_or: true,
                ..FtsSearchQuery::default()
            })
            .unwrap();
        assert_eq!(with_or.len(), 1);
        assert_eq!(with_or[0].uuid, "msg-1");
    }

    #[test]
    fn facets_stats_and_settings_snapshots_reflect_live_database() {
        let (dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        let projects = store.list_projects(&SourceFilter::All).unwrap();
        assert_eq!(projects.len(), 2);
        assert_eq!(projects[0].project, "other-proj");
        assert_eq!(projects[1].project, "obelisk");
        assert_eq!(projects[1].session_count, 2);

        let sources = store.list_sources().unwrap();
        assert_eq!(sources.len(), 2);
        assert_eq!(sources[0].source, "claude");
        assert_eq!(sources[0].session_count, 2);
        assert_eq!(sources[1].source, "codex");
        assert_eq!(sources[1].session_count, 1);

        let stats = store.store_stats().unwrap();
        assert_eq!(stats.total_sessions, 3);
        assert_eq!(stats.titled_sessions, 2);
        assert_eq!(stats.quiet_sessions, 1);
        assert_eq!(stats.active_memories, 2);
        assert_eq!(stats.archived_memories, 1);
        assert!(stats.db_bytes > 0);

        let mut env = HashMap::new();
        env.insert(
            "OBELISK_HOME".to_string(),
            dir.path().to_string_lossy().to_string(),
        );
        let paths = resolve_obelisk_paths(dir.path(), &env, |p| p.exists()).unwrap();
        let snap = store.settings_snapshot(&paths).unwrap();
        assert!(snap.db_exists);
        assert!(snap.pragmas.is_some());
        assert_eq!(snap.stats.total_sessions, 3);

        let empty_dir = tempfile::tempdir().unwrap();
        let mut empty_env = HashMap::new();
        empty_env.insert(
            "OBELISK_HOME".to_string(),
            empty_dir.path().to_string_lossy().to_string(),
        );
        let empty_paths =
            resolve_obelisk_paths(empty_dir.path(), &empty_env, |p| p.exists()).unwrap();
        let without_db = ObeliskReadStore::settings_snapshot_without_db(&empty_paths);
        assert!(!without_db.db_exists);
        assert!(without_db.pragmas.is_none());
        assert_eq!(without_db.stats.db_bytes, 0);
    }

    #[test]
    fn subagent_tokens_derive_from_messages_when_null_and_detail_queries_execute() {
        let (_dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        assert_eq!(
            store.derive_subagent_tokens("agent-derived").unwrap(),
            Some(200)
        );
        assert_eq!(store.derive_subagent_tokens("agent-empty").unwrap(), None);

        let detail = store.load_session_detail("sess-2").unwrap();
        assert_eq!(
            detail.session.as_ref().map(|s| s.id.as_str()),
            Some("sess-2")
        );
        assert_eq!(detail.messages.len(), 1);
        assert_eq!(detail.messages[0].tool_calls.len(), 1);
        let attached_sa = detail.messages[0].tool_calls[0]
            .subagent
            .as_ref()
            .expect("subagent should attach to tc-1");
        assert_eq!(attached_sa.agent_id, "agent-derived");
        assert_eq!(attached_sa.total_tokens, Some(200));
        assert_eq!(detail.workflows.len(), 1);
        assert_eq!(detail.workflows[0].agents.len(), 1);
        assert_eq!(detail.summaries.len(), 1);
        assert_eq!(detail.summaries[0].id, "sum-1");

        let sub_detail = store.load_subagent_detail("agent-derived").unwrap();
        assert_eq!(sub_detail.len(), 1);
        assert_eq!(sub_detail[0].message.uuid, "msg-sub-1");
    }

    #[test]
    fn memories_support_stage1_and_stage3_inline_columns_and_hybrid_search() {
        let (dir, db_path) = create_seeded_db();
        let store = ObeliskReadStore::open_read_only(&db_path).unwrap();

        let active = store.list_memories(false).unwrap();
        assert_eq!(active.len(), 2);
        assert_eq!(active[0].id, "mem-active-file");
        assert_eq!(active[0].body_source, MemoryBodySource::LocalFile);
        assert!(active[0].body.contains("mmap_size = 64MiB"));
        assert_eq!(active[0].updated_at, "2026-03-02T12:00:00.000Z");
        assert_eq!(active[0].session_title.as_deref(), Some("Fix OAuth token refresh"));
        assert_eq!(active[0].content_hash.len(), 16);

        assert_eq!(active[1].id, "mem-active-fallback");
        assert_eq!(active[1].body_source, MemoryBodySource::SummaryFallback);
        assert_eq!(
            active[1].body,
            "GPUI uniform_list virtualization contract"
        );

        let all = store.list_memories(true).unwrap();
        assert_eq!(all.len(), 3);
        let archived = all.iter().find(|m| m.id == "mem-archived").unwrap();
        assert!(archived.is_archived());
        // Archived record without updated_at column uses deleted_at over created_at
        assert_eq!(archived.updated_at, "2026-03-03T15:00:00.000Z");

        // Search matching markdown file body (not in memories_fts summary/path!)
        let body_hits = store.search_memories("64MiB", false).unwrap();
        assert_eq!(body_hits.len(), 1);
        assert_eq!(body_hits[0].id, "mem-active-file");

        // Search via memories_fts + punctuation tolerance
        let fts_hits = store
            .search_memories("virtualization: contract", false)
            .unwrap();
        assert_eq!(fts_hits.len(), 1);
        assert_eq!(fts_hits[0].id, "mem-active-fallback");

        // Upgrade schema in-place to Stage 3 sync-ready columns (`body`, `updated_at`)
        drop(store);
        let writer = rusqlite::Connection::open(&db_path).unwrap();
        writer
            .execute_batch(
                "ALTER TABLE memories ADD COLUMN body TEXT;\n\
                 ALTER TABLE memories ADD COLUMN updated_at TEXT;",
            )
            .unwrap();
        writer
            .execute(
                "UPDATE memories SET body = ?1, updated_at = ?2 WHERE id = 'mem-active-fallback'",
                rusqlite::params![
                    "Synced inline markdown body from cloud peer",
                    "2026-03-05T00:00:00.000Z"
                ],
            )
            .unwrap();
        drop(writer);

        let stage3_store = ObeliskReadStore::open_read_only(&db_path).unwrap();
        let stage3_memories = stage3_store.list_memories(false).unwrap();
        let upgraded = stage3_memories
            .iter()
            .find(|m| m.id == "mem-active-fallback")
            .unwrap();
        assert_eq!(upgraded.body_source, MemoryBodySource::InlineColumn);
        assert_eq!(upgraded.body, "Synced inline markdown body from cloud peer");
        assert_eq!(upgraded.updated_at, "2026-03-05T00:00:00.000Z");

        // Record with NULL inline body still falls back to LocalFile seamlessly
        let local_peer = stage3_memories
            .iter()
            .find(|m| m.id == "mem-active-file")
            .unwrap();
        assert_eq!(local_peer.body_source, MemoryBodySource::LocalFile);
        drop(dir);
    }
}
