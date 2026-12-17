// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use rusqlite::{OptionalExtension, Row, params};

use crate::StoreResult;
use crate::assemble::assemble_session_detail;
use crate::conn::ObeliskStore;
use crate::types::{
    AssembledSessionDetail, CatalogueQuery, CatalogueSnapshot, FtsSearchHit, MemoryAnchor,
    MemoryRecord, MemoryScope, PayloadPolicy, ProjectFacet, RawMessageRow, RawToolCallRow,
    RawToolResultRow, ResolvedMemoryBody, SessionDetailInput, SessionSummaryRow, SourceFacet,
    SubagentRow, SummaryRow, WorkflowAgentRow, WorkflowRow, format_project_label,
};

pub fn build_safe_fts_query(raw: &str, join_op: &str) -> Option<String> {
    let tokens: Vec<String> = raw
        .split(|c: char| !c.is_alphanumeric())
        .filter(|t| !t.is_empty())
        .take(12)
        .map(|t| format!("\"{t}\""))
        .collect();
    if tokens.is_empty() {
        None
    } else {
        Some(tokens.join(join_op))
    }
}

pub fn resolve_memory_body(record: &MemoryRecord) -> ResolvedMemoryBody {
    if let Some(body) = record.body.as_ref().filter(|b| !b.is_empty()) {
        return ResolvedMemoryBody::Inline(body.clone());
    }
    if let Some(path_str) = record.path.as_ref().filter(|p| !p.is_empty()) {
        let path = PathBuf::from(path_str);
        return match std::fs::read_to_string(&path) {
            Ok(markdown) if !markdown.is_empty() => ResolvedMemoryBody::FromFile { path, markdown },
            Ok(_) => ResolvedMemoryBody::MissingFile {
                path,
                error: "File is empty".to_string(),
            },
            Err(err) => ResolvedMemoryBody::MissingFile {
                path,
                error: err.to_string(),
            },
        };
    }
    ResolvedMemoryBody::Empty
}

fn normalize_filter(raw: Option<&str>) -> Option<&str> {
    raw.map(str::trim)
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("all"))
}

fn policy_limit_param(policy: PayloadPolicy) -> i64 {
    match policy {
        PayloadPolicy::Full => -1,
        PayloadPolicy::BoundedInline { max_inline_bytes } => {
            i64::try_from(max_inline_bytes).unwrap_or(i64::MAX)
        }
    }
}

fn clamp_utf8_preview(
    value: Option<String>,
    total_bytes: usize,
    policy: PayloadPolicy,
) -> (Option<String>, bool) {
    match policy {
        PayloadPolicy::Full => (value, false),
        PayloadPolicy::BoundedInline { max_inline_bytes } => {
            let is_truncated = total_bytes > max_inline_bytes;
            let clamped = value.map(|mut s| {
                if s.len() > max_inline_bytes {
                    let end = s.floor_char_boundary(max_inline_bytes);
                    s.truncate(end);
                }
                s
            });
            (clamped, is_truncated)
        }
    }
}

fn map_session_summary_row(row: &Row<'_>) -> rusqlite::Result<SessionSummaryRow> {
    let title: Option<String> = row.get(1)?;
    let is_quiet = title.as_deref().is_none_or(|t| t.is_empty());
    Ok(SessionSummaryRow {
        id: row.get(0)?,
        title,
        project: row.get(2)?,
        project_path: row.get(3)?,
        started_at: row.get(4)?,
        ended_at: row.get(5)?,
        git_branch: row.get(6)?,
        version: row.get(7)?,
        message_count: row.get::<_, Option<i64>>(8)?.unwrap_or(0),
        jsonl_path: row.get(9)?,
        source: row
            .get::<_, Option<String>>(10)?
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "claude".to_string()),
        started_by: row.get(11)?,
        is_quiet,
    })
}

fn map_raw_message_row(row: &Row<'_>) -> rusqlite::Result<RawMessageRow> {
    Ok(RawMessageRow {
        uuid: row.get(0)?,
        session_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
        message_type: row.get(2)?,
        parent_uuid: row.get(3)?,
        timestamp: row.get(4)?,
        role: row.get(5)?,
        text: row.get(6)?,
        content_type: row.get(7)?,
        is_meta: row.get::<_, Option<i64>>(8)?.unwrap_or(0) != 0,
        visibility: row.get(9)?,
        model: row.get(10)?,
        is_sidechain: row.get::<_, Option<i64>>(11)?.unwrap_or(0) != 0,
        agent_id: row.get(12)?,
        input_tokens: row.get(13)?,
        output_tokens: row.get(14)?,
        cwd: row.get(15)?,
        skill: row.get(16)?,
        turn_duration_ms: row.get(17)?,
        source: row.get(18)?,
        harness_kind: row.get(19)?,
    })
}

fn parse_memory_anchors(raw: Option<&str>) -> Vec<MemoryAnchor> {
    let Some(json_str) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return Vec::new();
    };
    serde_json::from_str::<Vec<MemoryAnchor>>(json_str).unwrap_or_default()
}

fn map_memory_row(row: &Row<'_>) -> rusqlite::Result<MemoryRecord> {
    let anchors_raw: Option<String> = row.get(7)?;
    Ok(MemoryRecord {
        id: row.get(0)?,
        session_id: row.get(1)?,
        session_title: row.get(2)?,
        project: row.get(3)?,
        message_start: row.get(4)?,
        message_end: row.get(5)?,
        path: row.get(6)?,
        anchors: parse_memory_anchors(anchors_raw.as_deref()),
        summary: row.get(8)?,
        body: row.get(9)?,
        created_at: row.get(10)?,
        updated_at: row.get(11)?,
        deleted_at: row.get(12)?,
        deleted_reason: row.get(13)?,
    })
}

fn is_missing_table_error(err: &rusqlite::Error) -> bool {
    matches!(err, rusqlite::Error::SqliteFailure(_, Some(msg)) if msg.contains("no such table"))
}

impl ObeliskStore {
    pub fn list_projects(&self, source: Option<&str>) -> StoreResult<Vec<ProjectFacet>> {
        let source_filter = normalize_filter(source);
        let mut stmt = match self.conn.prepare_cached(
            "SELECT project,
                    MAX(project_path) AS project_path,
                    COUNT(*) AS session_count,
                    MAX(COALESCE(ended_at, started_at)) AS last_active
             FROM sessions
             WHERE project IS NOT NULL AND project != ''
               AND (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
             GROUP BY project
             ORDER BY last_active DESC, project ASC",
        ) {
            Ok(s) => s,
            Err(err) if is_missing_table_error(&err) => return Ok(Vec::new()),
            Err(err) => return Err(err.into()),
        };

        let facets = stmt
            .query_map(params![source_filter], |row| {
                let project: String = row.get(0)?;
                let project_path: Option<String> = row.get(1)?;
                let count: i64 = row.get(2)?;
                let last_active: Option<String> = row.get(3)?;
                let display_label = format_project_label(Some(&project), project_path.as_deref());
                Ok(ProjectFacet {
                    project,
                    project_path,
                    display_label,
                    session_count: usize::try_from(count).unwrap_or(0),
                    last_active,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;

        Ok(facets)
    }

    pub fn list_sources(&self) -> StoreResult<Vec<SourceFacet>> {
        let mut stmt = match self.conn.prepare_cached(
            "SELECT COALESCE(NULLIF(source, ''), 'claude') AS src,
                    COUNT(*) AS session_count,
                    MAX(COALESCE(ended_at, started_at)) AS last_active
             FROM sessions
             GROUP BY src
             ORDER BY session_count DESC, src ASC",
        ) {
            Ok(s) => s,
            Err(err) if is_missing_table_error(&err) => return Ok(Vec::new()),
            Err(err) => return Err(err.into()),
        };

        let sources = stmt
            .query_map([], |row| {
                let source: String = row.get(0)?;
                let count: i64 = row.get(1)?;
                let last_active: Option<String> = row.get(2)?;
                Ok(SourceFacet {
                    source,
                    session_count: usize::try_from(count).unwrap_or(0),
                    last_active,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;

        Ok(sources)
    }

    pub fn search_messages_fts(
        &self,
        raw_query: &str,
        source: Option<&str>,
        project: Option<&str>,
        limit: usize,
    ) -> StoreResult<Vec<FtsSearchHit>> {
        let q = raw_query.trim();
        if q.is_empty() || limit == 0 {
            return Ok(Vec::new());
        }
        let source_filter = normalize_filter(source);
        let project_filter = normalize_filter(project);
        let limit_i64 = i64::try_from(limit).unwrap_or(i64::MAX);

        let run_match = |fts_expr: &str| -> rusqlite::Result<Vec<FtsSearchHit>> {
            let mut stmt = self.conn.prepare_cached(
                "SELECT m.uuid,
                        m.session_id,
                        COALESCE(snippet(messages_fts, 2, '«', '»', '…', 24), '') AS snippet,
                        m.role,
                        m.type,
                        m.content_type,
                        m.timestamp,
                        m.model,
                        m.cwd,
                        COALESCE(NULLIF(s.source, ''), NULLIF(m.source, ''), 'claude') AS source,
                        s.title AS session_title,
                        s.project AS session_project,
                        s.project_path AS session_project_path,
                        s.git_branch AS session_branch,
                        messages_fts.rank AS rank
                 FROM messages_fts
                 JOIN messages m ON m.rowid = messages_fts.rowid
                 LEFT JOIN sessions s ON s.id = m.session_id
                 WHERE messages_fts MATCH ?1
                   AND COALESCE(m.is_meta, 0) = 0
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                   AND (?2 IS NULL OR COALESCE(NULLIF(s.source, ''), NULLIF(m.source, ''), 'claude') = ?2)
                   AND (?3 IS NULL OR s.project = ?3)
                 ORDER BY messages_fts.rank ASC, m.timestamp DESC, m.uuid DESC
                 LIMIT ?4",
            )?;
            let rows = stmt
                .query_map(
                    params![fts_expr, source_filter, project_filter, limit_i64],
                    |row| {
                        Ok(FtsSearchHit {
                            message_uuid: row.get(0)?,
                            session_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                            snippet: row.get(2)?,
                            role: row.get(3)?,
                            message_type: row.get(4)?,
                            content_type: row.get(5)?,
                            timestamp: row.get(6)?,
                            model: row.get(7)?,
                            cwd: row.get(8)?,
                            source: row.get(9)?,
                            session_title: row.get(10)?,
                            session_project: row.get(11)?,
                            session_project_path: row.get(12)?,
                            session_branch: row.get(13)?,
                            rank: row.get(14)?,
                        })
                    },
                )?
                .collect::<Result<Vec<_>, _>>()?;
            Ok(rows)
        };

        let hits = match run_match(q) {
            Ok(rows) => rows,
            Err(err) if is_missing_table_error(&err) => return Ok(Vec::new()),
            Err(_) => {
                let Some(safe_and) = build_safe_fts_query(q, " ") else {
                    return Ok(Vec::new());
                };
                run_match(&safe_and).unwrap_or_default()
            }
        };

        if hits.is_empty()
            && q.chars().any(char::is_whitespace)
            && let Some(safe_or) = build_safe_fts_query(q, " OR ")
        {
            return Ok(run_match(&safe_or).unwrap_or_default());
        }

        Ok(hits)
    }

    pub fn load_catalogue(&self, query: &CatalogueQuery) -> StoreResult<CatalogueSnapshot> {
        let source_filter = normalize_filter(query.source.as_deref());
        let project_filter = normalize_filter(query.project.as_deref());
        let search_term = query
            .search
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty());

        let projects = self.list_projects(source_filter)?;
        let sources = self.list_sources()?;

        let total_session_count: usize = self
            .conn
            .query_row("SELECT COUNT(*) FROM sessions", [], |r| r.get::<_, i64>(0))
            .map(|c| usize::try_from(c).unwrap_or(0))
            .unwrap_or(0);

        let quiet_count: usize = self
            .conn
            .query_row(
                "SELECT COUNT(*)
                 FROM sessions
                 WHERE (title IS NULL OR title = '')
                   AND (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
                   AND (?2 IS NULL OR project = ?2)",
                params![source_filter, project_filter],
                |r| r.get::<_, i64>(0),
            )
            .map(|c| usize::try_from(c).unwrap_or(0))
            .unwrap_or(0);

        let include_quiet_flag = i64::from(query.include_quiet);

        if let Some(q) = search_term {
            let fts_limit = query.limit.saturating_add(query.offset).max(100);
            let fts_hits = self.search_messages_fts(q, source_filter, project_filter, fts_limit)?;

            let mut fts_session_order: Vec<String> = Vec::new();
            let mut fts_seen: HashSet<String> = HashSet::new();
            for hit in &fts_hits {
                if !hit.session_id.is_empty() && fts_seen.insert(hit.session_id.clone()) {
                    fts_session_order.push(hit.session_id.clone());
                }
            }

            let meta_sql = if query.sort_desc {
                "SELECT id, title, project, project_path, started_at, ended_at,
                        git_branch, version, message_count, jsonl_path,
                        COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
                 FROM sessions
                 WHERE (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
                   AND (?2 IS NULL OR project = ?2)
                   AND (?3 = 1 OR (title IS NOT NULL AND title != ''))
                   AND catalogue_contains(title, project, git_branch, ?4) = 1
                 ORDER BY COALESCE(ended_at, started_at) DESC, id DESC"
            } else {
                "SELECT id, title, project, project_path, started_at, ended_at,
                        git_branch, version, message_count, jsonl_path,
                        COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
                 FROM sessions
                 WHERE (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
                   AND (?2 IS NULL OR project = ?2)
                   AND (?3 = 1 OR (title IS NOT NULL AND title != ''))
                   AND catalogue_contains(title, project, git_branch, ?4) = 1
                 ORDER BY COALESCE(ended_at, started_at) ASC, id ASC"
            };

            let meta_sessions: Vec<SessionSummaryRow> = match self.conn.prepare_cached(meta_sql) {
                Ok(mut stmt) => stmt
                    .query_map(
                        params![source_filter, project_filter, include_quiet_flag, q],
                        map_session_summary_row,
                    )?
                    .collect::<Result<Vec<_>, _>>()?,
                Err(err) if is_missing_table_error(&err) => Vec::new(),
                Err(err) => return Err(err.into()),
            };

            let mut by_id: HashMap<String, SessionSummaryRow> = meta_sessions
                .iter()
                .map(|s| (s.id.clone(), s.clone()))
                .collect();

            for sid in &fts_session_order {
                if !by_id.contains_key(sid)
                    && let Some(row) = self.query_filtered_session_by_id(
                        sid,
                        source_filter,
                        project_filter,
                        include_quiet_flag,
                    )?
                {
                    by_id.insert(sid.clone(), row);
                }
            }

            let mut combined: Vec<SessionSummaryRow> =
                Vec::with_capacity(fts_session_order.len() + meta_sessions.len());
            let mut emitted: HashSet<String> = HashSet::new();

            for sid in &fts_session_order {
                if let Some(row) = by_id.get(sid)
                    && emitted.insert(sid.clone())
                {
                    combined.push(row.clone());
                }
            }
            for row in meta_sessions {
                if emitted.insert(row.id.clone()) {
                    combined.push(row);
                }
            }

            let sessions = if query.limit == 0 {
                Vec::new()
            } else {
                combined
                    .into_iter()
                    .skip(query.offset)
                    .take(query.limit)
                    .collect()
            };

            return Ok(CatalogueSnapshot {
                db_missing: false,
                sessions,
                fts_hits,
                quiet_count,
                total_session_count,
                projects,
                sources,
            });
        }

        if query.limit == 0 {
            return Ok(CatalogueSnapshot {
                db_missing: false,
                sessions: Vec::new(),
                fts_hits: Vec::new(),
                quiet_count,
                total_session_count,
                projects,
                sources,
            });
        }

        let list_sql = if query.sort_desc {
            "SELECT id, title, project, project_path, started_at, ended_at,
                    git_branch, version, message_count, jsonl_path,
                    COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
             FROM sessions
             WHERE (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
               AND (?2 IS NULL OR project = ?2)
               AND (?3 = 1 OR (title IS NOT NULL AND title != ''))
             ORDER BY COALESCE(ended_at, started_at) DESC, id DESC
             LIMIT ?4 OFFSET ?5"
        } else {
            "SELECT id, title, project, project_path, started_at, ended_at,
                    git_branch, version, message_count, jsonl_path,
                    COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
             FROM sessions
             WHERE (?1 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?1)
               AND (?2 IS NULL OR project = ?2)
               AND (?3 = 1 OR (title IS NOT NULL AND title != ''))
             ORDER BY COALESCE(ended_at, started_at) ASC, id ASC
             LIMIT ?4 OFFSET ?5"
        };

        let limit_i64 = i64::try_from(query.limit).unwrap_or(i64::MAX);
        let offset_i64 = i64::try_from(query.offset).unwrap_or(0);

        let sessions = match self.conn.prepare_cached(list_sql) {
            Ok(mut stmt) => stmt
                .query_map(
                    params![
                        source_filter,
                        project_filter,
                        include_quiet_flag,
                        limit_i64,
                        offset_i64
                    ],
                    map_session_summary_row,
                )?
                .collect::<Result<Vec<_>, _>>()?,
            Err(err) if is_missing_table_error(&err) => Vec::new(),
            Err(err) => return Err(err.into()),
        };

        Ok(CatalogueSnapshot {
            db_missing: false,
            sessions,
            fts_hits: Vec::new(),
            quiet_count,
            total_session_count,
            projects,
            sources,
        })
    }

    fn query_filtered_session_by_id(
        &self,
        session_id: &str,
        source_filter: Option<&str>,
        project_filter: Option<&str>,
        include_quiet_flag: i64,
    ) -> StoreResult<Option<SessionSummaryRow>> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT id, title, project, project_path, started_at, ended_at,
                    git_branch, version, message_count, jsonl_path,
                    COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
             FROM sessions
             WHERE id = ?1
               AND (?2 IS NULL OR COALESCE(NULLIF(source, ''), 'claude') = ?2)
               AND (?3 IS NULL OR project = ?3)
               AND (?4 = 1 OR (title IS NOT NULL AND title != ''))",
        )?;
        let row = stmt
            .query_row(
                params![
                    session_id,
                    source_filter,
                    project_filter,
                    include_quiet_flag
                ],
                map_session_summary_row,
            )
            .optional()?;
        Ok(row)
    }

    fn query_session_by_id(&self, session_id: &str) -> StoreResult<Option<SessionSummaryRow>> {
        let mut stmt = match self.conn.prepare_cached(
            "SELECT id, title, project, project_path, started_at, ended_at,
                    git_branch, version, message_count, jsonl_path,
                    COALESCE(NULLIF(source, ''), 'claude') AS source, started_by
             FROM sessions
             WHERE id = ?1",
        ) {
            Ok(s) => s,
            Err(err) if is_missing_table_error(&err) => return Ok(None),
            Err(err) => return Err(err.into()),
        };
        Ok(stmt
            .query_row(params![session_id], map_session_summary_row)
            .optional()?)
    }

    pub fn load_session_detail(
        &self,
        session_id: &str,
        policy: PayloadPolicy,
    ) -> StoreResult<Option<AssembledSessionDetail>> {
        let Some(session) = self.query_session_by_id(session_id)? else {
            return Ok(None);
        };

        let inline_cap = policy_limit_param(policy);

        let messages: Vec<RawMessageRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                        m.content_type, COALESCE(m.is_meta, 0), m.visibility, m.model,
                        COALESCE(m.is_sidechain, 0), m.agent_id, m.input_tokens, m.output_tokens,
                        m.cwd, m.skill, m.turn_duration_ms, m.source, m.harness_kind
                 FROM messages m
                 WHERE m.session_id = ?1
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY m.timestamp ASC, m.uuid ASC",
            )?;
            stmt.query_map(params![session_id], map_raw_message_row)?
                .collect::<Result<Vec<_>, _>>()?
        };

        // Mandatory `ORDER BY tc.rowid ASC` prevents SQLite from choosing `idx_tc_session_name`
        // and sorting tool calls alphabetically by tool name instead of source order (ADR-0007).
        let tool_calls: Vec<RawToolCallRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT tc.id,
                        tc.message_uuid,
                        tc.session_id,
                        tc.name,
                        tc.presentation,
                        CASE
                          WHEN ?2 >= 0 AND COALESCE(octet_length(tc.input_json), 0) > ?2
                            THEN substr(tc.input_json, 1, ?2)
                          ELSE tc.input_json
                        END AS input_preview,
                        COALESCE(octet_length(tc.input_json), 0) AS input_total_bytes,
                        tc.file_path
                 FROM messages m
                 CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
                 WHERE m.session_id = ?1
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                   AND tc.session_id = ?1
                 ORDER BY tc.rowid ASC",
            )?;
            stmt.query_map(params![session_id, inline_cap], |row| {
                let raw_input: Option<String> = row.get(5)?;
                let total_bytes = usize::try_from(row.get::<_, i64>(6)?).unwrap_or(0);
                let (input_json, is_truncated_preview) =
                    clamp_utf8_preview(raw_input, total_bytes, policy);
                Ok(RawToolCallRow {
                    id: row.get(0)?,
                    message_uuid: row.get(1)?,
                    session_id: row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                    name: row.get(3)?,
                    presentation: row.get(4)?,
                    input_json,
                    input_total_bytes: total_bytes,
                    is_truncated_preview,
                    file_path: row.get(7)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let tool_results: Vec<RawToolResultRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT tr.tool_use_id,
                        tr.message_uuid,
                        tr.session_id,
                        CASE
                          WHEN ?2 >= 0 AND COALESCE(octet_length(tr.content), 0) > ?2
                            THEN substr(tr.content, 1, ?2)
                          ELSE tr.content
                        END AS content_preview,
                        COALESCE(octet_length(tr.content), 0) AS content_total_bytes,
                        tr.file_path,
                        COALESCE(tr.is_error, 0)
                 FROM messages m
                 CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
                 WHERE m.session_id = ?1
                   AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                   AND tr.session_id = ?1
                 ORDER BY tr.rowid ASC",
            )?;
            stmt.query_map(params![session_id, inline_cap], |row| {
                let raw_content: Option<String> = row.get(3)?;
                let total_bytes = usize::try_from(row.get::<_, i64>(4)?).unwrap_or(0);
                let (content, is_truncated_preview) =
                    clamp_utf8_preview(raw_content, total_bytes, policy);
                Ok(RawToolResultRow {
                    tool_use_id: row.get(0)?,
                    message_uuid: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    session_id: row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                    content,
                    content_total_bytes: total_bytes,
                    is_truncated_preview,
                    file_path: row.get(5)?,
                    is_error: row.get::<_, i64>(6)? != 0,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        // ADR-0010 null-fill token derivation: explicit stored `sa.total_tokens` (including 0)
        // wins; only NULL falls back to SUM(input_tokens + output_tokens) across usage-bearing
        // sidechain messages, staying NULL if none carry token counts.
        let subagents: Vec<SubagentRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT sa.agent_id,
                        sa.session_id,
                        sa.parent_tool_use_id,
                        sa.agent_type,
                        sa.description,
                        sa.duration_ms,
                        COALESCE(
                          sa.total_tokens,
                          (SELECT CASE WHEN COUNT(*) > 0
                                       THEN SUM(COALESCE(m.input_tokens, 0) + COALESCE(m.output_tokens, 0))
                                       ELSE NULL END
                           FROM messages m
                           WHERE m.agent_id = sa.agent_id
                             AND (m.input_tokens IS NOT NULL OR m.output_tokens IS NOT NULL))
                        ) AS total_tokens,
                        (SELECT COUNT(*)
                         FROM messages m
                         WHERE m.agent_id = sa.agent_id
                           AND COALESCE(m.visibility, 'visible') = 'visible') AS message_count
                 FROM subagents sa
                 WHERE sa.session_id = ?1
                 ORDER BY sa.rowid ASC",
            )?;
            stmt.query_map(params![session_id], |row| {
                Ok(SubagentRow {
                    agent_id: row.get(0)?,
                    session_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    parent_tool_use_id: row.get(2)?,
                    agent_type: row.get(3)?,
                    description: row.get(4)?,
                    duration_ms: row.get(5)?,
                    total_tokens: row.get(6)?,
                    message_count: usize::try_from(row.get::<_, i64>(7)?).unwrap_or(0),
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let workflows: Vec<WorkflowRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT run_id, session_id, parent_tool_use_id, task_id, script, result_json,
                        timestamp, COALESCE(agent_count, 0), duration_ms, total_tokens,
                        status, workflow_name
                 FROM workflows
                 WHERE session_id = ?1
                 ORDER BY rowid ASC",
            )?;
            stmt.query_map(params![session_id], |row| {
                Ok(WorkflowRow {
                    run_id: row.get(0)?,
                    session_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    parent_tool_use_id: row.get(2)?,
                    task_id: row.get(3)?,
                    script: row.get(4)?,
                    result_json: row.get(5)?,
                    timestamp: row.get(6)?,
                    agent_count: usize::try_from(row.get::<_, i64>(7)?).unwrap_or(0),
                    duration_ms: row.get(8)?,
                    total_tokens: row.get(9)?,
                    status: row.get(10)?,
                    workflow_name: row.get(11)?,
                    agents: Vec::new(),
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let workflow_agents: Vec<WorkflowAgentRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT agent_id, run_id, session_id, agent_type, description,
                        phase, label, model, state, duration_ms, tokens, tool_calls
                 FROM workflow_agents
                 WHERE session_id = ?1
                    OR run_id IN (SELECT run_id FROM workflows WHERE session_id = ?1)
                 ORDER BY rowid ASC",
            )?;
            stmt.query_map(params![session_id], |row| {
                Ok(WorkflowAgentRow {
                    agent_id: row.get(0)?,
                    run_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    session_id: row.get::<_, Option<String>>(2)?.unwrap_or_default(),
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
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let summaries: Vec<SummaryRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT id, session_id, timestamp, source, content,
                        COALESCE(visibility, 'visible') AS visibility,
                        input_tokens, output_tokens
                 FROM summaries
                 WHERE session_id = ?1
                   AND COALESCE(visibility, 'visible') = 'visible'
                 ORDER BY COALESCE(timestamp, '') ASC, id ASC",
            )?;
            stmt.query_map(params![session_id], |row| {
                Ok(SummaryRow {
                    id: row.get(0)?,
                    session_id: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    timestamp: row.get(2)?,
                    source: row.get(3)?,
                    content: row.get(4)?,
                    visibility: row.get(5)?,
                    input_tokens: row.get(6)?,
                    output_tokens: row.get(7)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let assembled = assemble_session_detail(SessionDetailInput {
            session: Some(session),
            messages,
            tool_calls,
            tool_results,
            subagents,
            workflows,
            workflow_agents,
            summaries,
        });

        Ok(Some(assembled))
    }

    pub fn load_subagent_detail(
        &self,
        agent_id: &str,
        policy: PayloadPolicy,
    ) -> StoreResult<AssembledSessionDetail> {
        let inline_cap = policy_limit_param(policy);

        let messages: Vec<RawMessageRow> = {
            let mut stmt = match self.conn.prepare_cached(
                "SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                        m.content_type, COALESCE(m.is_meta, 0), m.visibility, m.model,
                        COALESCE(m.is_sidechain, 0), m.agent_id, m.input_tokens, m.output_tokens,
                        m.cwd, m.skill, m.turn_duration_ms, m.source, m.harness_kind
                 FROM messages m
                 WHERE m.agent_id = ?1
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY m.timestamp ASC, m.uuid ASC",
            ) {
                Ok(s) => s,
                Err(err) if is_missing_table_error(&err) => {
                    return Ok(AssembledSessionDetail::default());
                }
                Err(err) => return Err(err.into()),
            };
            stmt.query_map(params![agent_id], map_raw_message_row)?
                .collect::<Result<Vec<_>, _>>()?
        };

        // If `agent_id` has no sidechain rows under `messages.agent_id` yet exists as a promoted
        // standalone child session in `sessions`, load its first-class session detail directly.
        if messages.is_empty()
            && let Some(child_detail) = self.load_session_detail(agent_id, policy)?
        {
            return Ok(child_detail);
        }

        let child_session = self.query_session_by_id(agent_id)?;

        // Mandatory `ORDER BY tc.rowid ASC` preserves source tool call order inside subagent turns.
        let tool_calls: Vec<RawToolCallRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT tc.id,
                        tc.message_uuid,
                        tc.session_id,
                        tc.name,
                        tc.presentation,
                        CASE
                          WHEN ?2 >= 0 AND COALESCE(octet_length(tc.input_json), 0) > ?2
                            THEN substr(tc.input_json, 1, ?2)
                          ELSE tc.input_json
                        END AS input_preview,
                        COALESCE(octet_length(tc.input_json), 0) AS input_total_bytes,
                        tc.file_path
                 FROM tool_calls tc
                 JOIN messages m ON m.uuid = tc.message_uuid
                 WHERE m.agent_id = ?1
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY tc.rowid ASC",
            )?;
            stmt.query_map(params![agent_id, inline_cap], |row| {
                let raw_input: Option<String> = row.get(5)?;
                let total_bytes = usize::try_from(row.get::<_, i64>(6)?).unwrap_or(0);
                let (input_json, is_truncated_preview) =
                    clamp_utf8_preview(raw_input, total_bytes, policy);
                Ok(RawToolCallRow {
                    id: row.get(0)?,
                    message_uuid: row.get(1)?,
                    session_id: row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                    name: row.get(3)?,
                    presentation: row.get(4)?,
                    input_json,
                    input_total_bytes: total_bytes,
                    is_truncated_preview,
                    file_path: row.get(7)?,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        let tool_results: Vec<RawToolResultRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT tr.tool_use_id,
                        tr.message_uuid,
                        tr.session_id,
                        CASE
                          WHEN ?2 >= 0 AND COALESCE(octet_length(tr.content), 0) > ?2
                            THEN substr(tr.content, 1, ?2)
                          ELSE tr.content
                        END AS content_preview,
                        COALESCE(octet_length(tr.content), 0) AS content_total_bytes,
                        tr.file_path,
                        COALESCE(tr.is_error, 0)
                 FROM tool_results tr
                 JOIN messages m ON m.uuid = tr.message_uuid
                 WHERE m.agent_id = ?1
                   AND COALESCE(m.visibility, 'visible') = 'visible'
                 ORDER BY tr.rowid ASC",
            )?;
            stmt.query_map(params![agent_id, inline_cap], |row| {
                let raw_content: Option<String> = row.get(3)?;
                let total_bytes = usize::try_from(row.get::<_, i64>(4)?).unwrap_or(0);
                let (content, is_truncated_preview) =
                    clamp_utf8_preview(raw_content, total_bytes, policy);
                Ok(RawToolResultRow {
                    tool_use_id: row.get(0)?,
                    message_uuid: row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    session_id: row.get::<_, Option<String>>(2)?.unwrap_or_default(),
                    content,
                    content_total_bytes: total_bytes,
                    is_truncated_preview,
                    file_path: row.get(5)?,
                    is_error: row.get::<_, i64>(6)? != 0,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?
        };

        Ok(assemble_session_detail(SessionDetailInput {
            session: child_session,
            messages,
            tool_calls,
            tool_results,
            ..SessionDetailInput::default()
        }))
    }

    pub fn load_tool_call_full_input(&self, call_id: &str) -> StoreResult<Option<String>> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT tc.input_json
             FROM tool_calls tc
             LEFT JOIN messages m ON m.uuid = tc.message_uuid
             WHERE tc.id = ?1
               AND (m.uuid IS NULL OR COALESCE(m.visibility, 'visible') = 'visible')",
        )?;
        let value: Option<Option<String>> =
            stmt.query_row(params![call_id], |r| r.get(0)).optional()?;
        Ok(value.flatten())
    }

    pub fn load_tool_result_full_content(&self, tool_use_id: &str) -> StoreResult<Option<String>> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT tr.content
             FROM tool_results tr
             LEFT JOIN messages m ON m.uuid = tr.message_uuid
             WHERE tr.tool_use_id = ?1
               AND (m.uuid IS NULL OR COALESCE(m.visibility, 'visible') = 'visible')",
        )?;
        let value: Option<Option<String>> = stmt
            .query_row(params![tool_use_id], |r| r.get(0))
            .optional()?;
        Ok(value.flatten())
    }

    pub fn load_message_full_text(&self, message_uuid: &str) -> StoreResult<Option<String>> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT m.text
             FROM messages m
             WHERE m.uuid = ?1
               AND COALESCE(m.visibility, 'visible') = 'visible'",
        )?;
        let value: Option<Option<String>> = stmt
            .query_row(params![message_uuid], |r| r.get(0))
            .optional()?;
        Ok(value.flatten())
    }

    pub fn list_memories(
        &self,
        scope: MemoryScope,
        search: Option<&str>,
    ) -> StoreResult<Vec<MemoryRecord>> {
        if !self.caps.has_memories_table {
            return Ok(Vec::new());
        }

        let search_term = search.map(str::trim).filter(|s| !s.is_empty());
        let fts_matched_rowids = if let Some(q) = search_term {
            self.search_memories_fts_rowids(q)
        } else {
            HashSet::new()
        };

        let body_expr = if self.caps.has_body_col {
            "m.body"
        } else {
            "NULL"
        };
        let updated_expr = if self.caps.has_updated_at_col {
            "m.updated_at"
        } else {
            "NULL"
        };
        let order_expr = if self.caps.has_updated_at_col {
            "COALESCE(NULLIF(m.updated_at, ''), m.created_at) DESC, m.id DESC"
        } else {
            "m.created_at DESC, m.id DESC"
        };
        let scope_clause = match scope {
            MemoryScope::Active => "(m.deleted_at IS NULL OR m.deleted_at = '')",
            MemoryScope::Archived => "(m.deleted_at IS NOT NULL AND m.deleted_at != '')",
            MemoryScope::All => "1 = 1",
        };

        let sql = format!(
            "SELECT m.id,
                    m.session_id,
                    s.title AS session_title,
                    m.project,
                    m.message_start,
                    m.message_end,
                    m.path,
                    m.anchors,
                    m.summary,
                    {body_expr} AS body,
                    m.created_at,
                    {updated_expr} AS updated_at,
                    m.deleted_at,
                    m.deleted_reason,
                    m.rowid,
                    memory_contains(m.summary, m.path, m.id, m.project, {body_expr}, ?1) AS direct_match
             FROM memories m
             LEFT JOIN sessions s ON s.id = m.session_id
             WHERE {scope_clause}
             ORDER BY {order_expr}"
        );

        let mut stmt = self.conn.prepare(&sql)?;
        let mut records = Vec::new();
        let mut rows = stmt.query(params![search_term])?;
        while let Some(row) = rows.next()? {
            if search_term.is_some() {
                let rowid: i64 = row.get(14)?;
                let direct_match: i64 = row.get(15)?;
                if direct_match == 0 && !fts_matched_rowids.contains(&rowid) {
                    continue;
                }
            }
            records.push(map_memory_row(row)?);
        }

        Ok(records)
    }

    fn search_memories_fts_rowids(&self, q: &str) -> HashSet<i64> {
        if !self.caps.has_memories_fts {
            return HashSet::new();
        }
        let run_fts = |expr: &str| -> rusqlite::Result<HashSet<i64>> {
            let mut stmt = self
                .conn
                .prepare_cached("SELECT rowid FROM memories_fts WHERE memories_fts MATCH ?1")?;
            let ids = stmt
                .query_map(params![expr], |r| r.get::<_, i64>(0))?
                .collect::<Result<HashSet<_>, _>>()?;
            Ok(ids)
        };
        if let Ok(ids) = run_fts(q) {
            if !ids.is_empty() {
                return ids;
            }
        } else if let Some(safe) = build_safe_fts_query(q, " ")
            && let Ok(ids) = run_fts(&safe)
        {
            return ids;
        }
        HashSet::new()
    }

    pub fn get_memory(&self, id: &str) -> StoreResult<Option<MemoryRecord>> {
        if !self.caps.has_memories_table {
            return Ok(None);
        }
        let body_expr = if self.caps.has_body_col {
            "m.body"
        } else {
            "NULL"
        };
        let updated_expr = if self.caps.has_updated_at_col {
            "m.updated_at"
        } else {
            "NULL"
        };
        let sql = format!(
            "SELECT m.id,
                    m.session_id,
                    s.title AS session_title,
                    m.project,
                    m.message_start,
                    m.message_end,
                    m.path,
                    m.anchors,
                    m.summary,
                    {body_expr} AS body,
                    m.created_at,
                    {updated_expr} AS updated_at,
                    m.deleted_at,
                    m.deleted_reason
             FROM memories m
             LEFT JOIN sessions s ON s.id = m.session_id
             WHERE m.id = ?1"
        );
        let mut stmt = self.conn.prepare(&sql)?;
        Ok(stmt.query_row(params![id], map_memory_row).optional()?)
    }
}
