// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Sync-ready durable memory reader supporting both stock Stage 1 `memories` tables
//! and sync-extended (`body`, `updated_at`, `content_hash`) schemas in read-only mode.

use std::collections::HashSet;
use std::fmt::Write as _;
use std::io::Read as _;
use std::path::Path;

use rusqlite::types::Value;
use rusqlite::{Connection, OptionalExtension, params_from_iter};
use sha2::{Digest, Sha256};

use crate::catalogue::table_columns;
use crate::db::{build_safe_fts5_or_query, build_safe_fts5_query, table_exists};
use crate::types::{MemoriesQuery, MemoryRecordView};

const MAX_MEMORY_FILE_BYTES: usize = 512 * 1024;
const EPOCH_ISO_FALLBACK: &str = "1970-01-01T00:00:00.000Z";

#[derive(Debug, Clone)]
struct MemoriesSchemaShape {
    has_sessions: bool,
    has_deleted_at: bool,
    has_deleted_reason: bool,
    has_anchors: bool,
    has_message_start: bool,
    has_message_end: bool,
    has_body: bool,
    has_updated_at: bool,
    has_content_hash: bool,
}

impl MemoriesSchemaShape {
    fn inspect(conn: &Connection) -> Result<Option<Self>, String> {
        if !table_exists(conn, "memories")? {
            return Ok(None);
        }
        let cols: HashSet<String> = table_columns(conn, "memories")?.into_iter().collect();
        let has_sessions = table_exists(conn, "sessions")?;
        Ok(Some(Self {
            has_sessions,
            has_deleted_at: cols.contains("deleted_at"),
            has_deleted_reason: cols.contains("deleted_reason"),
            has_anchors: cols.contains("anchors"),
            has_message_start: cols.contains("message_start"),
            has_message_end: cols.contains("message_end"),
            has_body: cols.contains("body"),
            has_updated_at: cols.contains("updated_at"),
            has_content_hash: cols.contains("content_hash"),
        }))
    }

    fn select_columns_sql(&self) -> String {
        let deleted_at = if self.has_deleted_at {
            "m.deleted_at"
        } else {
            "NULL"
        };
        let deleted_reason = if self.has_deleted_reason {
            "m.deleted_reason"
        } else {
            "NULL"
        };
        let anchors = if self.has_anchors {
            "m.anchors"
        } else {
            "NULL"
        };
        let msg_start = if self.has_message_start {
            "m.message_start"
        } else {
            "NULL"
        };
        let msg_end = if self.has_message_end {
            "m.message_end"
        } else {
            "NULL"
        };
        let body = if self.has_body { "m.body" } else { "NULL" };
        let updated_at = if self.has_updated_at {
            "m.updated_at"
        } else {
            "NULL"
        };
        let content_hash = if self.has_content_hash {
            "m.content_hash"
        } else {
            "NULL"
        };
        let session_title = if self.has_sessions {
            "NULLIF(s.title, '')"
        } else {
            "NULL"
        };

        format!(
            "m.id, m.session_id, m.project, {msg_start}, {msg_end}, m.path, {anchors}, \
             m.summary, m.created_at, {deleted_at}, {deleted_reason}, {body}, {updated_at}, \
             {content_hash}, {session_title}"
        )
    }

    fn join_clause_sql(&self) -> &'static str {
        if self.has_sessions {
            "FROM memories m LEFT JOIN sessions s ON s.id = m.session_id"
        } else {
            "FROM memories m"
        }
    }

    fn order_by_sql(&self) -> &'static str {
        match (self.has_updated_at, self.has_deleted_at) {
            (true, true) => {
                "ORDER BY COALESCE(NULLIF(m.updated_at, ''), m.deleted_at, m.created_at, '') DESC, m.id ASC"
            }
            (true, false) => {
                "ORDER BY COALESCE(NULLIF(m.updated_at, ''), m.created_at, '') DESC, m.id ASC"
            }
            (false, true) => "ORDER BY COALESCE(m.deleted_at, m.created_at, '') DESC, m.id ASC",
            (false, false) => "ORDER BY COALESCE(m.created_at, '') DESC, m.id ASC",
        }
    }
}

#[derive(Debug)]
struct RawMemoryRow {
    id: String,
    session_id: Option<String>,
    project: Option<String>,
    message_start: Option<String>,
    message_end: Option<String>,
    path: Option<String>,
    anchors: Option<String>,
    summary: Option<String>,
    created_at: Option<String>,
    deleted_at: Option<String>,
    deleted_reason: Option<String>,
    inline_body: Option<String>,
    stored_updated_at: Option<String>,
    stored_content_hash: Option<String>,
    session_title: Option<String>,
}

impl RawMemoryRow {
    fn from_sql_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            id: row.get(0)?,
            session_id: row.get(1)?,
            project: row.get(2)?,
            message_start: row.get(3)?,
            message_end: row.get(4)?,
            path: row.get(5)?,
            anchors: row.get(6)?,
            summary: row.get(7)?,
            created_at: row.get(8)?,
            deleted_at: row.get(9)?,
            deleted_reason: row.get(10)?,
            inline_body: row.get(11)?,
            stored_updated_at: row.get(12)?,
            stored_content_hash: row.get(13)?,
            session_title: row.get(14)?,
        })
    }

    fn into_view(self) -> MemoryRecordView {
        let summary = self.summary.unwrap_or_default();

        let (body, body_source) = if let Some(inline) = self
            .inline_body
            .filter(|text| !text.is_empty())
        {
            (inline, "inline".to_string())
        } else if let Some(file_text) = self
            .path
            .as_deref()
            .filter(|p| !p.trim().is_empty())
            .and_then(|p| read_utf8_file_capped(Path::new(p), MAX_MEMORY_FILE_BYTES))
        {
            (file_text, "file".to_string())
        } else {
            (summary.clone(), "summary-fallback".to_string())
        };

        let clean_created = self.created_at.filter(|s| !s.trim().is_empty());
        let clean_deleted = self.deleted_at.filter(|s| !s.trim().is_empty());

        let updated_at = if let Some(stored) = self
            .stored_updated_at
            .filter(|s| !s.trim().is_empty())
        {
            stored
        } else {
            match (&clean_deleted, &clean_created) {
                (Some(del), Some(cre)) => {
                    if del >= cre {
                        del.clone()
                    } else {
                        cre.clone()
                    }
                }
                (Some(del), None) => del.clone(),
                (None, Some(cre)) => cre.clone(),
                (None, None) => EPOCH_ISO_FALLBACK.to_string(),
            }
        };

        let content_hash = if let Some(stored_hash) = self
            .stored_content_hash
            .filter(|s| !s.trim().is_empty())
        {
            stored_hash
        } else {
            compute_memory_content_hash(&self.id, &body, &updated_at, clean_deleted.as_deref())
        };

        MemoryRecordView {
            id: self.id,
            body,
            updated_at,
            deleted_at: clean_deleted,
            deleted_reason: self.deleted_reason,
            content_hash,
            body_source,
            summary,
            project: self.project,
            session_id: self.session_id,
            session_title: self.session_title,
            message_start: self.message_start,
            message_end: self.message_end,
            path: self.path,
            anchors: self.anchors,
            created_at: clean_created,
        }
    }
}

fn read_utf8_file_capped(path: &Path, max_bytes: usize) -> Option<String> {
    if !path.is_file() {
        return None;
    }
    let file = std::fs::File::open(path).ok()?;
    let mut buf = Vec::new();
    file.take(max_bytes as u64).read_to_end(&mut buf).ok()?;
    match std::str::from_utf8(&buf) {
        Ok(valid) => Some(valid.to_owned()),
        Err(err) if err.error_len().is_none() => {
            let prefix = &buf[..err.valid_up_to()];
            std::str::from_utf8(prefix).ok().map(ToOwned::to_owned)
        }
        Err(_) => None,
    }
}

/// Computes the deterministic SHA-256 sync digest over `"{id}\0{body}\0{updated_at}\0{deleted_at}"`.
pub fn compute_memory_content_hash(
    id: &str,
    body: &str,
    updated_at: &str,
    deleted_at: Option<&str>,
) -> String {
    let mut hasher = Sha256::new();
    hasher.update(id.as_bytes());
    hasher.update(b"\0");
    hasher.update(body.as_bytes());
    hasher.update(b"\0");
    hasher.update(updated_at.as_bytes());
    hasher.update(b"\0");
    hasher.update(deleted_at.unwrap_or("").as_bytes());
    let digest = hasher.finalize();

    let mut hex = String::with_capacity(64);
    for &byte in digest.as_slice() {
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

fn run_memories_fts_attempt(conn: &Connection, expr: &str) -> rusqlite::Result<HashSet<String>> {
    let mut stmt = conn.prepare(
        "SELECT m.id
         FROM memories_fts
         JOIN memories m ON m.rowid = memories_fts.rowid
         WHERE memories_fts MATCH ?1",
    )?;
    let rows = stmt.query_map([expr], |row| row.get::<_, String>(0))?;
    let mut ids = HashSet::new();
    for item in rows {
        ids.insert(item?);
    }
    Ok(ids)
}

fn search_memories_fts(conn: &Connection, raw_query: &str) -> Result<HashSet<String>, String> {
    if !table_exists(conn, "memories_fts")? {
        return Ok(HashSet::new());
    }
    match run_memories_fts_attempt(conn, raw_query) {
        Ok(ids) => Ok(ids),
        Err(_) => match build_safe_fts5_query(raw_query) {
            Some(safe_and) => {
                let ids = run_memories_fts_attempt(conn, &safe_and)
                    .map_err(|err| format!("memories_fts search failed for fallback query: {err}"))?;
                if !ids.is_empty() {
                    return Ok(ids);
                }
                match build_safe_fts5_or_query(raw_query) {
                    Some(safe_or) => run_memories_fts_attempt(conn, &safe_or).map_err(|err| {
                        format!("memories_fts search failed for OR fallback query: {err}")
                    }),
                    None => Ok(ids),
                }
            }
            None => Ok(HashSet::new()),
        },
    }
}

/// Queries sync-ready durable memories with `only_deleted`, `include_deleted`, `project`,
/// and `memories_fts` + body/summary/path search filters.
pub fn query_memories(
    conn: &Connection,
    opts: &MemoriesQuery,
) -> Result<Vec<MemoryRecordView>, String> {
    let Some(shape) = MemoriesSchemaShape::inspect(conn)? else {
        return Ok(Vec::new());
    };

    let only_deleted = opts.only_deleted == Some(true);
    let include_deleted = opts.include_deleted == Some(true);
    if only_deleted && !shape.has_deleted_at {
        return Ok(Vec::new());
    }

    let mut clauses: Vec<&str> = Vec::new();
    let mut params: Vec<Value> = Vec::new();

    if shape.has_deleted_at {
        if only_deleted {
            clauses.push("m.deleted_at IS NOT NULL");
        } else if !include_deleted {
            clauses.push("m.deleted_at IS NULL");
        }
    }

    if let Some(proj) = opts
        .project
        .as_deref()
        .filter(|p| !p.trim().is_empty() && !p.trim().eq_ignore_ascii_case("all"))
    {
        clauses.push("m.project = ?");
        params.push(Value::Text(proj.to_string()));
    }

    let trimmed_query = opts
        .query
        .as_deref()
        .map(str::trim)
        .filter(|q| !q.is_empty());

    let limit = opts.limit.unwrap_or(200).clamp(1, 2_000) as usize;

    let where_sql = if clauses.is_empty() {
        String::new()
    } else {
        format!("WHERE {}", clauses.join(" AND "))
    };

    let select_cols = shape.select_columns_sql();
    let from_join = shape.join_clause_sql();
    let order_by = shape.order_by_sql();

    let sql = if trimmed_query.is_none() {
        params.push(Value::Integer(limit as i64));
        format!("SELECT {select_cols} {from_join} {where_sql} {order_by} LIMIT ?")
    } else {
        format!("SELECT {select_cols} {from_join} {where_sql} {order_by}")
    };

    let fts_matches = match trimmed_query {
        Some(q) => search_memories_fts(conn, q)?,
        None => HashSet::new(),
    };
    let lower_query = trimmed_query.map(str::to_lowercase);

    let mut stmt = conn
        .prepare(&sql)
        .map_err(|err| format!("Failed to prepare memories query: {err}"))?;
    let rows = stmt
        .query_map(params_from_iter(params), RawMemoryRow::from_sql_row)
        .map_err(|err| format!("Failed to execute memories query: {err}"))?;

    let mut out = Vec::new();
    for entry in rows {
        let raw = entry.map_err(|err| format!("Failed to decode memory row: {err}"))?;
        let view = raw.into_view();

        if let Some(needle) = &lower_query {
            let matched = fts_matches.contains(&view.id)
                || view.body.to_lowercase().contains(needle)
                || view.summary.to_lowercase().contains(needle)
                || view
                    .path
                    .as_deref()
                    .is_some_and(|p| p.to_lowercase().contains(needle));
            if !matched {
                continue;
            }
        }

        out.push(view);
        if out.len() >= limit {
            break;
        }
    }

    Ok(out)
}

/// Queries a single sync-ready durable memory record by `id` (active or archived).
pub fn query_memory_by_id(
    conn: &Connection,
    id: &str,
) -> Result<Option<MemoryRecordView>, String> {
    let Some(shape) = MemoriesSchemaShape::inspect(conn)? else {
        return Ok(None);
    };

    let select_cols = shape.select_columns_sql();
    let from_join = shape.join_clause_sql();
    let sql = format!("SELECT {select_cols} {from_join} WHERE m.id = ?1 LIMIT 1");

    let raw = conn
        .query_row(&sql, [id], RawMemoryRow::from_sql_row)
        .optional()
        .map_err(|err| format!("Failed to query memory {id}: {err}"))?;

    Ok(raw.map(RawMemoryRow::into_view))
}

#[cfg(test)]
mod tests {
    use rusqlite::Connection;

    use super::{compute_memory_content_hash, query_memories, query_memory_by_id};
    use crate::types::MemoriesQuery;

    const SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

    #[test]
    fn resolves_file_body_summary_fallback_and_tombstone_sync_fields() {
        let dir = tempfile::tempdir().expect("tempdir");
        let md_path = dir.path().join("wal-tuning.md");
        std::fs::write(&md_path, "# WAL Contract\n\nUse cache_size = -16000.").expect("write md");

        let conn = Connection::open_in_memory().expect("in-memory db");
        conn.execute_batch(SCHEMA_SQL).expect("schema");
        conn.execute(
            "INSERT INTO sessions (id, title, project, source) VALUES ('s1', 'WAL Session', 'obelisk', 'claude')",
            [],
        )
        .expect("insert session");

        conn.execute(
            "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at)
             VALUES ('mem-file', 's1', 'obelisk', ?1, 'WAL pragma summary', '2026-12-15T10:00:00.000Z', NULL)",
            [md_path.to_string_lossy().as_ref()],
        )
        .expect("insert mem-file");

        conn.execute(
            "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at)
             VALUES ('mem-missing', 's1', 'dotfiles', '/nonexistent/xdg.md', 'XDG layout summary', '2026-12-16T09:00:00.000Z', NULL)",
            [],
        )
        .expect("insert mem-missing");

        conn.execute(
            "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, deleted_reason)
             VALUES ('mem-del', 's1', 'obelisk', NULL, 'Old draft', '2026-12-10T08:00:00.000Z', '2026-12-16T18:30:00.000Z', 'Superseded')",
            [],
        )
        .expect("insert mem-del");

        let active = query_memories(&conn, &MemoriesQuery::default()).expect("active memories");
        assert_eq!(active.len(), 2);

        let file_rec = query_memory_by_id(&conn, "mem-file")
            .expect("by id")
            .expect("exists");
        assert_eq!(file_rec.body_source, "file");
        assert!(file_rec.body.contains("cache_size = -16000"));
        assert_eq!(file_rec.updated_at, "2026-12-15T10:00:00.000Z");
        assert_eq!(file_rec.session_title.as_deref(), Some("WAL Session"));
        assert_eq!(
            file_rec.content_hash,
            compute_memory_content_hash("mem-file", &file_rec.body, &file_rec.updated_at, None)
        );

        let fallback_rec = query_memory_by_id(&conn, "mem-missing")
            .expect("by id")
            .expect("exists");
        assert_eq!(fallback_rec.body_source, "summary-fallback");
        assert_eq!(fallback_rec.body, "XDG layout summary");

        let archived = query_memories(
            &conn,
            &MemoriesQuery {
                only_deleted: Some(true),
                ..MemoriesQuery::default()
            },
        )
        .expect("archived memories");
        assert_eq!(archived.len(), 1);
        assert_eq!(archived[0].id, "mem-del");
        assert_eq!(archived[0].updated_at, "2026-12-16T18:30:00.000Z");
        assert_eq!(archived[0].deleted_reason.as_deref(), Some("Superseded"));

        // Searching file-backed body content (`-16000`) finds `mem-file` without FTS syntax error.
        let body_hits = query_memories(
            &conn,
            &MemoriesQuery {
                query: Some("-16000".to_string()),
                ..MemoriesQuery::default()
            },
        )
        .expect("search body");
        assert_eq!(body_hits.len(), 1);
        assert_eq!(body_hits[0].id, "mem-file");
    }

    #[test]
    fn supports_sync_extended_inline_columns() {
        let conn = Connection::open_in_memory().expect("in-memory db");
        conn.execute_batch(
            "CREATE TABLE memories (
                id TEXT PRIMARY KEY,
                session_id TEXT,
                project TEXT,
                path TEXT,
                summary TEXT,
                created_at TEXT,
                deleted_at TEXT,
                deleted_reason TEXT,
                body TEXT,
                updated_at TEXT,
                content_hash TEXT
            );
            INSERT INTO memories (id, project, summary, created_at, body, updated_at, content_hash)
            VALUES ('sync-1', 'obelisk', 'Short', '2026-12-01T00:00:00Z', '# Inline Body', '2026-12-17T01:00:00Z', 'abc123hash');",
        )
        .expect("seed extended");

        let rec = query_memory_by_id(&conn, "sync-1")
            .expect("query")
            .expect("found");
        assert_eq!(rec.body_source, "inline");
        assert_eq!(rec.body, "# Inline Body");
        assert_eq!(rec.updated_at, "2026-12-17T01:00:00Z");
        assert_eq!(rec.content_hash, "abc123hash");
    }
}
