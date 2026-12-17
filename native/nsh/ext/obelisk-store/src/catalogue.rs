// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Startup bootstrap, aggregate stats, provider/project facet queries, and FTS5-backed
//! Sessions catalogue pagination.

use std::collections::HashMap;
use std::path::Path;

use rusqlite::types::Value;
use rusqlite::{Connection, params_from_iter};

use crate::db::{
    StoreDb, build_safe_fts5_or_query, build_safe_fts5_query, read_pragmas, register_functions,
    table_exists,
};
use crate::types::{
    BootstrapSnapshot, CatalogueQuery, ProjectSummary, ResolvedPaths, SessionCatalogueItem,
    SessionCataloguePage, SourceSummary, StoreStats,
};

pub(crate) fn table_columns(conn: &Connection, table_name: &str) -> Result<Vec<String>, String> {
    let pragma = format!("PRAGMA table_info(\"{}\")", table_name.replace('"', "\"\""));
    let mut stmt = conn
        .prepare(&pragma)
        .map_err(|err| format!("Failed to prepare {pragma}: {err}"))?;
    let rows = stmt
        .query_map([], |row| row.get::<_, String>(1))
        .map_err(|err| format!("Failed to read {pragma}: {err}"))?;

    let mut cols = Vec::new();
    for col in rows {
        cols.push(
            col.map_err(|err| format!("Failed to decode column from {pragma}: {err}"))?
                .to_lowercase(),
        );
    }
    Ok(cols)
}

/// Maps a canonical lowercase provider source identifier to its human-readable label.
pub fn format_source_label(source_id: &str) -> String {
    match source_id {
        "claude" => "Claude Code".to_string(),
        "codex" => "Codex".to_string(),
        "pi" => "Pi".to_string(),
        "kimi" => "Kimi Code".to_string(),
        "omp" => "OMP".to_string(),
        "opencode" => "OpenCode".to_string(),
        "antigravity" => "Antigravity".to_string(),
        "copilot" => "GitHub Copilot".to_string(),
        "deepseek" => "DeepSeek".to_string(),
        other => title_case_identifier(other),
    }
}

fn title_case_identifier(raw: &str) -> String {
    let words: Vec<String> = raw
        .split(['-', '_', ' '])
        .filter(|part| !part.is_empty())
        .map(|part| {
            let mut chars = part.chars();
            match chars.next() {
                Some(first) => {
                    let mut out = first.to_uppercase().to_string();
                    out.push_str(&chars.as_str().to_lowercase());
                    out
                }
                None => String::new(),
            }
        })
        .collect();

    if words.is_empty() {
        raw.to_string()
    } else {
        words.join(" ")
    }
}

fn normalize_source_filter(source: Option<&str>) -> Option<String> {
    let trimmed = source?.trim();
    if trimmed.is_empty() || trimmed.eq_ignore_ascii_case("all") {
        None
    } else {
        Some(trimmed.to_lowercase())
    }
}

fn normalize_project_filter(project: Option<&str>) -> Option<String> {
    let raw = project?;
    if raw.trim().is_empty() || raw.trim().eq_ignore_ascii_case("all") {
        None
    } else {
        Some(raw.to_string())
    }
}

fn clamp_u32(val: i64) -> u32 {
    if val <= 0 {
        0
    } else if val > i64::from(u32::MAX) {
        u32::MAX
    } else {
        val as u32
    }
}

/// Loads startup paths, pragma report, aggregate stats, source/project facets, and first catalogue page.
pub fn query_bootstrap(
    paths: &ResolvedPaths,
    db: &mut StoreDb,
) -> Result<BootstrapSnapshot, String> {
    let metadata_never_index = Path::new(&paths.metadata_never_index_path).exists();
    match db.connection()? {
        Some(conn) => {
            let pragmas = Some(read_pragmas(conn)?);
            let stats = query_stats(conn)?;
            let sources = query_sources(conn)?;
            let projects = query_projects(conn, None)?;
            let initial_catalogue = query_catalogue(conn, &CatalogueQuery::default())?;
            Ok(BootstrapSnapshot {
                paths: paths.clone(),
                db_exists: true,
                metadata_never_index,
                pragmas,
                stats,
                sources,
                projects,
                initial_catalogue,
            })
        }
        None => Ok(BootstrapSnapshot {
            paths: paths.clone(),
            db_exists: false,
            metadata_never_index,
            pragmas: None,
            stats: StoreStats::default(),
            sources: Vec::new(),
            projects: Vec::new(),
            initial_catalogue: SessionCataloguePage::default(),
        }),
    }
}

/// Queries aggregate counts across `sessions`, `messages`, and `memories`, returning 0 for any absent table.
pub fn query_stats(conn: &Connection) -> Result<StoreStats, String> {
    let mut stats = StoreStats::default();

    if table_exists(conn, "sessions")? {
        let (total, titled, quiet) = conn
            .query_row(
                "SELECT
                    COUNT(*),
                    COALESCE(SUM(CASE WHEN title IS NOT NULL AND title != '' THEN 1 ELSE 0 END), 0),
                    COALESCE(SUM(CASE WHEN title IS NULL OR title = '' THEN 1 ELSE 0 END), 0)
                 FROM sessions",
                [],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, i64>(1)?,
                        row.get::<_, i64>(2)?,
                    ))
                },
            )
            .map_err(|err| format!("Failed to query sessions stats: {err}"))?;
        stats.sessions = clamp_u32(total);
        stats.titled_sessions = clamp_u32(titled);
        stats.quiet_sessions = clamp_u32(quiet);
    }

    if table_exists(conn, "messages")? {
        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM messages", [], |row| row.get(0))
            .map_err(|err| format!("Failed to query messages stats: {err}"))?;
        stats.messages = clamp_u32(count);
    }

    if table_exists(conn, "memories")? {
        let cols = table_columns(conn, "memories")?;
        if cols.iter().any(|c| c == "deleted_at") {
            let (active, archived) = conn
                .query_row(
                    "SELECT
                        COALESCE(SUM(CASE WHEN deleted_at IS NULL THEN 1 ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN deleted_at IS NOT NULL THEN 1 ELSE 0 END), 0)
                     FROM memories",
                    [],
                    |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?)),
                )
                .map_err(|err| format!("Failed to query memories stats: {err}"))?;
            stats.memories_active = clamp_u32(active);
            stats.memories_archived = clamp_u32(archived);
        } else {
            let active: i64 = conn
                .query_row("SELECT COUNT(*) FROM memories", [], |row| row.get(0))
                .map_err(|err| format!("Failed to query memories count: {err}"))?;
            stats.memories_active = clamp_u32(active);
        }
    }

    Ok(stats)
}

/// Lists distinct provider sources present in `sessions` with human-readable labels and session counts.
pub fn query_sources(conn: &Connection) -> Result<Vec<SourceSummary>, String> {
    if !table_exists(conn, "sessions")? {
        return Ok(Vec::new());
    }

    let mut stmt = conn
        .prepare(
            "SELECT
                LOWER(COALESCE(NULLIF(TRIM(source), ''), 'claude')) AS source_id,
                COUNT(*) AS session_count
             FROM sessions
             GROUP BY source_id
             ORDER BY session_count DESC, source_id ASC",
        )
        .map_err(|err| format!("Failed to prepare sources query: {err}"))?;

    let rows = stmt
        .query_map([], |row| {
            let id: String = row.get(0)?;
            let count: i64 = row.get(1)?;
            Ok(SourceSummary {
                label: format_source_label(&id),
                id,
                session_count: clamp_u32(count),
            })
        })
        .map_err(|err| format!("Failed to execute sources query: {err}"))?;

    let mut out = Vec::new();
    for item in rows {
        out.push(item.map_err(|err| format!("Failed to decode source summary row: {err}"))?);
    }
    Ok(out)
}

/// Lists distinct projects present in `sessions`, optionally filtered by provider `source`.
pub fn query_projects(
    conn: &Connection,
    source: Option<&str>,
) -> Result<Vec<ProjectSummary>, String> {
    if !table_exists(conn, "sessions")? {
        return Ok(Vec::new());
    }

    let normalized_source = normalize_source_filter(source);
    let mut params: Vec<Value> = Vec::new();
    let mut where_sql = String::from("WHERE project IS NOT NULL AND TRIM(project) != ''");
    if let Some(src) = normalized_source {
        where_sql.push_str(" AND LOWER(COALESCE(NULLIF(TRIM(source), ''), 'claude')) = ?");
        params.push(Value::Text(src));
    }

    let sql = format!(
        "SELECT
            project,
            MAX(project_path) AS project_path,
            COUNT(*) AS session_count,
            MAX(COALESCE(ended_at, started_at)) AS last_active
         FROM sessions
         {where_sql}
         GROUP BY project
         ORDER BY last_active DESC, project ASC"
    );

    let mut stmt = conn
        .prepare(&sql)
        .map_err(|err| format!("Failed to prepare projects query: {err}"))?;
    let rows = stmt
        .query_map(params_from_iter(params), |row| {
            let project: String = row.get(0)?;
            let project_path: Option<String> = row.get(1)?;
            let count: i64 = row.get(2)?;
            let last_active: Option<String> = row.get(3)?;
            Ok(ProjectSummary {
                project,
                project_path,
                session_count: clamp_u32(count),
                last_active,
            })
        })
        .map_err(|err| format!("Failed to execute projects query: {err}"))?;

    let mut out = Vec::new();
    for item in rows {
        out.push(item.map_err(|err| format!("Failed to decode project summary row: {err}"))?);
    }
    Ok(out)
}

#[derive(Debug, Clone)]
struct FtsSessionHit {
    best_rank: f64,
    match_count: u32,
    top_uuid: String,
    snippet: Option<String>,
}

fn normalize_snippet(raw: Option<String>) -> Option<String> {
    let text = raw?;
    let collapsed = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if collapsed.is_empty() {
        None
    } else {
        Some(collapsed)
    }
}

fn run_messages_fts_attempt(
    conn: &Connection,
    fts_expr: &str,
) -> rusqlite::Result<HashMap<String, FtsSessionHit>> {
    let mut stmt = conn.prepare(
        "SELECT
            m.session_id,
            m.uuid,
            messages_fts.rank,
            snippet(messages_fts, 2, '«', '»', '…', 18)
         FROM messages_fts
         JOIN messages m ON m.rowid = messages_fts.rowid
         WHERE messages_fts MATCH ?1
           AND COALESCE(m.visibility, 'visible') = 'visible'
           AND COALESCE(m.is_meta, 0) = 0",
    )?;

    let rows = stmt.query_map([fts_expr], |row| {
        let session_id: Option<String> = row.get(0)?;
        let uuid: String = row.get(1)?;
        let rank: f64 = row.get::<_, Option<f64>>(2)?.unwrap_or(0.0);
        let snippet: Option<String> = row.get(3)?;
        Ok((session_id, uuid, rank, snippet))
    })?;

    let mut hits: HashMap<String, FtsSessionHit> = HashMap::new();
    for item in rows {
        let (Some(session_id), uuid, rank, raw_snippet) = item? else {
            continue;
        };
        if session_id.is_empty() {
            continue;
        }
        match hits.get_mut(&session_id) {
            Some(existing) => {
                existing.match_count = existing.match_count.saturating_add(1);
                if rank < existing.best_rank
                    || (rank == existing.best_rank && uuid < existing.top_uuid)
                {
                    existing.best_rank = rank;
                    existing.top_uuid = uuid;
                    if let Some(clean) = normalize_snippet(raw_snippet) {
                        existing.snippet = Some(clean);
                    }
                } else if existing.snippet.is_none()
                    && let Some(clean) = normalize_snippet(raw_snippet)
                {
                    existing.snippet = Some(clean);
                }
            }
            None => {
                hits.insert(
                    session_id,
                    FtsSessionHit {
                        best_rank: rank,
                        match_count: 1,
                        top_uuid: uuid,
                        snippet: normalize_snippet(raw_snippet),
                    },
                );
            }
        }
    }
    Ok(hits)
}

fn search_messages_fts(
    conn: &Connection,
    raw_query: &str,
) -> Result<HashMap<String, FtsSessionHit>, String> {
    match run_messages_fts_attempt(conn, raw_query) {
        Ok(hits) => Ok(hits),
        Err(_) => match build_safe_fts5_query(raw_query) {
            Some(safe_and) => {
                let hits = run_messages_fts_attempt(conn, &safe_and)
                    .map_err(|err| format!("messages_fts search failed for fallback query: {err}"))?;
                if !hits.is_empty() {
                    return Ok(hits);
                }
                match build_safe_fts5_or_query(raw_query) {
                    Some(safe_or) => run_messages_fts_attempt(conn, &safe_or).map_err(|err| {
                        format!("messages_fts search failed for OR fallback query: {err}")
                    }),
                    None => Ok(hits),
                }
            }
            None => Ok(HashMap::new()),
        },
    }
}

/// Queries the Sessions catalogue with `messages_fts` full-text search, `catalogue_contains`
/// metadata search, source/project/quiet filters, and deterministic ordering.
pub fn query_catalogue(
    conn: &Connection,
    opts: &CatalogueQuery,
) -> Result<SessionCataloguePage, String> {
    if !table_exists(conn, "sessions")? {
        return Ok(SessionCataloguePage::default());
    }

    let source_filter = normalize_source_filter(opts.source.as_deref());
    let project_filter = normalize_project_filter(opts.project.as_deref());
    let include_quiet = opts.include_quiet == Some(true);
    let direction = if opts.descending == Some(false) {
        "ASC"
    } else {
        "DESC"
    };
    let limit = opts.limit.unwrap_or(100).clamp(1, 200);
    let offset = opts.offset.unwrap_or(0);
    let trimmed_query = opts
        .query
        .as_deref()
        .map(str::trim)
        .filter(|q| !q.is_empty());

    let session_cols = table_columns(conn, "sessions")?;
    let started_by_expr = if session_cols.iter().any(|c| c == "started_by") {
        "s.started_by"
    } else {
        "NULL"
    };

    let mut base_clauses: Vec<&str> = Vec::new();
    let mut base_params: Vec<Value> = Vec::new();
    if let Some(src) = &source_filter {
        base_clauses.push("LOWER(COALESCE(NULLIF(TRIM(s.source), ''), 'claude')) = ?");
        base_params.push(Value::Text(src.clone()));
    }
    if let Some(proj) = &project_filter {
        base_clauses.push("s.project = ?");
        base_params.push(Value::Text(proj.clone()));
    }

    if let Some(raw_q) = trimmed_query {
        register_functions(conn)?;
        let can_fts = table_exists(conn, "messages_fts")? && table_exists(conn, "messages")?;
        let fts_hits = if can_fts {
            search_messages_fts(conn, raw_q)?
        } else {
            HashMap::new()
        };

        let lower_query = raw_q.to_lowercase();
        let mut sql_params: Vec<Value> = Vec::with_capacity(base_params.len() + 1);
        sql_params.push(Value::Text(lower_query));
        sql_params.extend(base_params);

        let where_sql = if base_clauses.is_empty() {
            String::new()
        } else {
            format!("WHERE {}", base_clauses.join(" AND "))
        };

        let sql = format!(
            "SELECT
                s.id,
                s.title,
                s.project,
                s.project_path,
                s.started_at,
                s.ended_at,
                s.git_branch,
                s.version,
                COALESCE(s.message_count, 0),
                s.jsonl_path,
                LOWER(COALESCE(NULLIF(TRIM(s.source), ''), 'claude')),
                {started_by_expr},
                catalogue_contains(s.title, s.project, s.git_branch, ?) AS meta_match
             FROM sessions s
             {where_sql}
             ORDER BY COALESCE(s.ended_at, s.started_at) {direction}, s.id {direction}"
        );

        let mut stmt = conn
            .prepare(&sql)
            .map_err(|err| format!("Failed to prepare FTS catalogue query: {err}"))?;
        let mapped = stmt
            .query_map(params_from_iter(sql_params), |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, Option<String>>(1)?,
                    row.get::<_, Option<String>>(2)?,
                    row.get::<_, Option<String>>(3)?,
                    row.get::<_, Option<String>>(4)?,
                    row.get::<_, Option<String>>(5)?,
                    row.get::<_, Option<String>>(6)?,
                    row.get::<_, Option<String>>(7)?,
                    row.get::<_, i64>(8)?,
                    row.get::<_, Option<String>>(9)?,
                    row.get::<_, String>(10)?,
                    row.get::<_, Option<String>>(11)?,
                    row.get::<_, i64>(12)?,
                ))
            })
            .map_err(|err| format!("Failed to execute FTS catalogue query: {err}"))?;

        let mut rows: Vec<SessionCatalogueItem> = Vec::new();
        let mut total: u32 = 0;
        let mut quiet_total: u32 = 0;

        for entry in mapped {
            let (
                id,
                raw_title,
                project,
                project_path,
                started_at,
                ended_at,
                git_branch,
                version,
                message_count,
                jsonl_path,
                source,
                started_by,
                meta_match,
            ) = entry.map_err(|err| format!("Failed to decode catalogue row: {err}"))?;

            let hit = fts_hits.get(&id);
            if meta_match == 0 && hit.is_none() {
                continue;
            }

            let is_quiet = raw_title.as_deref().is_none_or(str::is_empty);
            if is_quiet {
                quiet_total = quiet_total.saturating_add(1);
                if !include_quiet {
                    continue;
                }
            }

            let visible_idx = total;
            total = total.saturating_add(1);
            if visible_idx >= offset && rows.len() < limit as usize {
                let title = if is_quiet {
                    "(untitled)".to_string()
                } else {
                    raw_title.unwrap_or_default()
                };
                rows.push(SessionCatalogueItem {
                    id,
                    title,
                    is_quiet,
                    project,
                    project_path,
                    started_at,
                    ended_at,
                    git_branch,
                    version,
                    message_count: clamp_u32(message_count),
                    jsonl_path,
                    source,
                    started_by,
                    match_snippet: hit.and_then(|h| h.snippet.clone()),
                    match_message_uuid: hit.map(|h| h.top_uuid.clone()),
                    match_count: hit.map_or(0, |h| h.match_count),
                });
            }
        }

        return Ok(SessionCataloguePage {
            rows,
            total,
            quiet_total,
            used_fts: can_fts,
        });
    }

    // Non-search path: execute direct SQL counts and paginated query.
    let mut quiet_clauses = base_clauses.clone();
    quiet_clauses.push("(s.title IS NULL OR s.title = '')");
    let quiet_sql = format!(
        "SELECT COUNT(*) FROM sessions s WHERE {}",
        quiet_clauses.join(" AND ")
    );
    let quiet_count: i64 = conn
        .query_row(&quiet_sql, params_from_iter(base_params.clone()), |row| {
            row.get(0)
        })
        .map_err(|err| format!("Failed to query quiet session count: {err}"))?;

    let mut page_clauses = base_clauses;
    if !include_quiet {
        page_clauses.push("s.title IS NOT NULL AND s.title != ''");
    }
    let page_where = if page_clauses.is_empty() {
        String::new()
    } else {
        format!("WHERE {}", page_clauses.join(" AND "))
    };

    let count_sql = format!("SELECT COUNT(*) FROM sessions s {page_where}");
    let total_count: i64 = conn
        .query_row(&count_sql, params_from_iter(base_params.clone()), |row| {
            row.get(0)
        })
        .map_err(|err| format!("Failed to query catalogue total count: {err}"))?;

    let mut page_params = base_params;
    page_params.push(Value::Integer(i64::from(limit)));
    page_params.push(Value::Integer(i64::from(offset)));

    let rows_sql = format!(
        "SELECT
            s.id,
            s.title,
            s.project,
            s.project_path,
            s.started_at,
            s.ended_at,
            s.git_branch,
            s.version,
            COALESCE(s.message_count, 0),
            s.jsonl_path,
            LOWER(COALESCE(NULLIF(TRIM(s.source), ''), 'claude')),
            {started_by_expr}
         FROM sessions s
         {page_where}
         ORDER BY COALESCE(s.ended_at, s.started_at) {direction}, s.id {direction}
         LIMIT ? OFFSET ?"
    );

    let mut stmt = conn
        .prepare(&rows_sql)
        .map_err(|err| format!("Failed to prepare catalogue page query: {err}"))?;
    let mapped = stmt
        .query_map(params_from_iter(page_params), |row| {
            let id: String = row.get(0)?;
            let raw_title: Option<String> = row.get(1)?;
            let is_quiet = raw_title.as_deref().is_none_or(str::is_empty);
            let title = if is_quiet {
                "(untitled)".to_string()
            } else {
                raw_title.unwrap_or_default()
            };
            Ok(SessionCatalogueItem {
                id,
                title,
                is_quiet,
                project: row.get(2)?,
                project_path: row.get(3)?,
                started_at: row.get(4)?,
                ended_at: row.get(5)?,
                git_branch: row.get(6)?,
                version: row.get(7)?,
                message_count: clamp_u32(row.get::<_, i64>(8)?),
                jsonl_path: row.get(9)?,
                source: row.get(10)?,
                started_by: row.get(11)?,
                match_snippet: None,
                match_message_uuid: None,
                match_count: 0,
            })
        })
        .map_err(|err| format!("Failed to execute catalogue page query: {err}"))?;

    let mut rows = Vec::new();
    for item in mapped {
        rows.push(item.map_err(|err| format!("Failed to decode catalogue row: {err}"))?);
    }

    Ok(SessionCataloguePage {
        rows,
        total: clamp_u32(total_count),
        quiet_total: clamp_u32(quiet_count),
        used_fts: false,
    })
}

#[cfg(test)]
mod tests {
    use rusqlite::Connection;

    use super::{
        format_source_label, query_catalogue, query_projects, query_sources, query_stats,
    };
    use crate::types::CatalogueQuery;

    const SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

    fn seed_db() -> Connection {
        let conn = Connection::open_in_memory().expect("in-memory db");
        conn.execute_batch(SCHEMA_SQL).expect("apply schema");
        conn.execute_batch(
            "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, message_count, source)
             VALUES
               ('claude:obelisk:1', 'Optimize WAL reader', 'obelisk', '/ws/obelisk', '2026-12-15T10:00:00Z', '2026-12-15T10:10:00Z', 'nsh', 3, 'claude'),
               ('codex:obelisk:2', 'Port timeline', 'obelisk', '/ws/obelisk', '2026-12-16T10:00:00Z', '2026-12-16T10:20:00Z', 'main', 2, 'codex'),
               ('claude:scratch:quiet', '', 'scratch', '/ws/scratch', '2026-12-17T09:00:00Z', '2026-12-17T09:01:00Z', 'main', 1, 'claude');

             INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, source)
             VALUES
               ('m1', 'claude:obelisk:1', 'user', '2026-12-15T10:01:00Z', 'user', 'Tune cache_size = -16000 for foo-bar speed', 'text', 0, 'visible', 'claude'),
               ('m2', 'claude:obelisk:1', 'assistant', '2026-12-15T10:02:00Z', 'assistant', 'Hidden secret token_xyz', 'text', 0, 'inactive', 'claude'),
               ('m3', 'claude:obelisk:1', 'system', '2026-12-15T10:03:00Z', 'system', 'Meta checkpoint token_meta', 'text', 1, 'visible', 'claude'),
               ('m4', 'claude:scratch:quiet', 'user', '2026-12-17T09:00:00Z', 'user', 'foo-bar in quiet session', 'text', 0, 'visible', 'claude');",
        )
        .expect("seed data");
        conn
    }

    #[test]
    fn source_labels_cover_known_and_custom_providers() {
        assert_eq!(format_source_label("claude"), "Claude Code");
        assert_eq!(format_source_label("omp"), "OMP");
        assert_eq!(format_source_label("copilot"), "GitHub Copilot");
        assert_eq!(format_source_label("hermes"), "Hermes");
    }

    #[test]
    fn stats_sources_and_projects_aggregate_correctly() {
        let conn = seed_db();
        let stats = query_stats(&conn).expect("stats");
        assert_eq!(stats.sessions, 3);
        assert_eq!(stats.titled_sessions, 2);
        assert_eq!(stats.quiet_sessions, 1);
        assert_eq!(stats.messages, 4);

        let sources = query_sources(&conn).expect("sources");
        assert_eq!(sources.len(), 2);
        assert_eq!(sources[0].id, "claude");
        assert_eq!(sources[0].label, "Claude Code");
        assert_eq!(sources[0].session_count, 2);

        let codex_projects = query_projects(&conn, Some("codex")).expect("codex projects");
        assert_eq!(codex_projects.len(), 1);
        assert_eq!(codex_projects[0].project, "obelisk");
        assert_eq!(codex_projects[0].session_count, 1);
    }

    #[test]
    fn catalogue_fts_handles_syntax_edge_cases_and_excludes_inactive_and_meta() {
        let conn = seed_db();

        // Hyphenated and `= -16000` query must trigger safe FTS fallback without error.
        let page = query_catalogue(
            &conn,
            &CatalogueQuery {
                query: Some("foo-bar".to_string()),
                include_quiet: Some(false),
                ..CatalogueQuery::default()
            },
        )
        .expect("fts query");
        assert!(page.used_fts);
        assert_eq!(page.total, 1);
        assert_eq!(page.quiet_total, 1);
        assert_eq!(page.rows[0].id, "claude:obelisk:1");
        assert_eq!(page.rows[0].match_count, 1);
        assert_eq!(page.rows[0].match_message_uuid.as_deref(), Some("m1"));
        assert!(
            page.rows[0]
                .match_snippet
                .as_deref()
                .is_some_and(|s| s.contains('«') && s.contains('»'))
        );

        // Inactive and meta messages must not surface in FTS search.
        let hidden = query_catalogue(
            &conn,
            &CatalogueQuery {
                query: Some("token_xyz".to_string()),
                include_quiet: Some(true),
                ..CatalogueQuery::default()
            },
        )
        .expect("inactive search");
        assert_eq!(hidden.total, 0);

        let meta = query_catalogue(
            &conn,
            &CatalogueQuery {
                query: Some("token_meta".to_string()),
                include_quiet: Some(true),
                ..CatalogueQuery::default()
            },
        )
        .expect("meta search");
        assert_eq!(meta.total, 0);
    }
}
