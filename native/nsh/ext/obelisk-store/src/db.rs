// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Read-only WAL SQLite connection manager, pragma enforcement, and scalar UDFs.

use std::fs::Metadata;
use std::path::{Path, PathBuf};

use rusqlite::functions::FunctionFlags;
use rusqlite::types::ValueRef;
use rusqlite::{Connection, OpenFlags};

use crate::types::SqlitePragmaReport;

const READONLY_PRAGMAS_SQL: &str = "\
PRAGMA busy_timeout = 250;
PRAGMA cache_size = -16000;
PRAGMA temp_store = MEMORY;
PRAGMA mmap_size = 67108864;
PRAGMA query_only = ON;
";

#[cfg(unix)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileIdentity {
    dev: u64,
    ino: u64,
}

#[cfg(unix)]
impl FileIdentity {
    fn from_metadata(meta: &Metadata) -> Self {
        use std::os::unix::fs::MetadataExt as _;
        Self {
            dev: meta.dev(),
            ino: meta.ino(),
        }
    }
}

#[cfg(not(unix))]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileIdentity {
    len: u64,
    modified: Option<std::time::SystemTime>,
}

#[cfg(not(unix))]
impl FileIdentity {
    fn from_metadata(meta: &Metadata) -> Self {
        Self {
            len: meta.len(),
            modified: meta.modified().ok(),
        }
    }
}

/// Cached read-only SQLite connection wrapper tracking file replacement across `obelisk --build`.
pub struct StoreDb {
    db_path: PathBuf,
    conn: Option<Connection>,
    file_id: Option<FileIdentity>,
}

impl StoreDb {
    /// Creates a new `StoreDb` targeting `db_path` without touching disk until queried.
    pub fn new(db_path: PathBuf) -> Self {
        Self {
            db_path,
            conn: None,
            file_id: None,
        }
    }

    /// Target `obelisk.sqlite` path.
    pub fn db_path(&self) -> &Path {
        &self.db_path
    }

    /// Forces the cached connection to close so the next query reopens `db_path`.
    pub fn invalidate(&mut self) {
        self.conn = None;
        self.file_id = None;
    }

    /// Checks whether `db_path` was removed or atomically replaced on disk and drops any stale handle.
    pub fn refresh_if_needed(&mut self) {
        match std::fs::metadata(&self.db_path) {
            Ok(meta) if meta.is_file() => {
                let current_id = FileIdentity::from_metadata(&meta);
                if self.conn.is_some() && self.file_id != Some(current_id) {
                    self.invalidate();
                }
            }
            _ => {
                self.invalidate();
            }
        }
    }

    /// Returns a live read-only WAL connection if `db_path` exists as a regular file,
    /// or `Ok(None)` when uninitialized (never creates an empty database file).
    pub fn connection(&mut self) -> Result<Option<&Connection>, String> {
        let meta = match std::fs::metadata(&self.db_path) {
            Ok(meta) if meta.is_file() => meta,
            _ => {
                self.invalidate();
                return Ok(None);
            }
        };

        let current_id = FileIdentity::from_metadata(&meta);
        if self.conn.is_some() && self.file_id != Some(current_id) {
            self.invalidate();
        }

        if self.conn.is_none() {
            let conn = open_readonly_connection(&self.db_path)?;
            self.conn = Some(conn);
            self.file_id = Some(current_id);
        }

        Ok(self.conn.as_ref())
    }
}

/// Opens a strict read-only SQLite connection configured with Obelisk's Stage 1 WAL pragmas
/// and deterministic scalar functions.
pub fn open_readonly_connection(db_path: &Path) -> Result<Connection, String> {
    let flags = OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX;
    let conn = Connection::open_with_flags(db_path, flags).map_err(|err| {
        format!(
            "Failed to open read-only SQLite database {}: {err}",
            db_path.display()
        )
    })?;

    conn.execute_batch(READONLY_PRAGMAS_SQL).map_err(|err| {
        format!(
            "Failed to configure read-only SQLite pragmas on {}: {err}",
            db_path.display()
        )
    })?;

    register_functions(&conn)?;
    Ok(conn)
}

fn value_contains_lower(val: ValueRef<'_>, lower_needle: &str) -> bool {
    match val {
        ValueRef::Text(bytes) => match std::str::from_utf8(bytes) {
            Ok(text) => text.to_lowercase().contains(lower_needle),
            Err(_) => String::from_utf8_lossy(bytes)
                .to_lowercase()
                .contains(lower_needle),
        },
        _ => false,
    }
}

/// Registers Obelisk scalar SQLite functions (`catalogue_contains`) on `conn`.
pub fn register_functions(conn: &Connection) -> Result<(), String> {
    conn.create_scalar_function(
        "catalogue_contains",
        4,
        FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let needle = match ctx.get_raw(3) {
                ValueRef::Text(bytes) => String::from_utf8_lossy(bytes).to_lowercase(),
                _ => return Ok(0i64),
            };
            let matched = value_contains_lower(ctx.get_raw(0), &needle)
                || value_contains_lower(ctx.get_raw(1), &needle)
                || value_contains_lower(ctx.get_raw(2), &needle);
            Ok(if matched { 1i64 } else { 0i64 })
        },
    )
    .map_err(|err| format!("Failed to register SQLite function catalogue_contains: {err}"))
}

/// Reads active connection pragma values for diagnostics and verification.
pub fn read_pragmas(conn: &Connection) -> Result<SqlitePragmaReport, String> {
    // Refresh the WAL pager mark so `PRAGMA data_version` reflects commits from other connections.
    let _ = conn.query_row("PRAGMA schema_version;", [], |row| row.get::<_, i64>(0));

    let journal_mode = conn
        .query_row("PRAGMA journal_mode;", [], |row| row.get::<_, String>(0))
        .map_err(|err| format!("Failed to read PRAGMA journal_mode: {err}"))?
        .to_lowercase();

    let query_only_raw = conn
        .query_row("PRAGMA query_only;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA query_only: {err}"))?;

    let busy_timeout_ms = conn
        .query_row("PRAGMA busy_timeout;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA busy_timeout: {err}"))?;

    let cache_size_kib = conn
        .query_row("PRAGMA cache_size;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA cache_size: {err}"))?;

    let temp_store = conn
        .query_row("PRAGMA temp_store;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA temp_store: {err}"))?;

    let mmap_size_bytes = conn
        .query_row("PRAGMA mmap_size;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA mmap_size: {err}"))?;

    let page_size_bytes = conn
        .query_row("PRAGMA page_size;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA page_size: {err}"))?;

    let data_version = conn
        .query_row("PRAGMA data_version;", [], |row| row.get::<_, i64>(0))
        .map_err(|err| format!("Failed to read PRAGMA data_version: {err}"))?;

    Ok(SqlitePragmaReport {
        journal_mode,
        query_only: query_only_raw != 0,
        busy_timeout_ms,
        cache_size_kib,
        temp_store,
        mmap_size_bytes,
        page_size_bytes,
        data_version,
    })
}

pub(crate) fn table_exists(conn: &Connection, table_name: &str) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view') AND name = ?1)",
        [table_name],
        |row| row.get::<_, i64>(0),
    )
    .map(|exists| exists != 0)
    .map_err(|err| format!("Failed to inspect sqlite_master for {table_name}: {err}"))
}

/// Converts arbitrary user search text into a syntax-safe FTS5 quoted-token AND query
/// (`"foo" "bar"`) when raw `MATCH` encounters FTS5 operators or punctuation.
pub(crate) fn build_safe_fts5_query(raw: &str) -> Option<String> {
    let tokens: Vec<&str> = raw
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|tok| !tok.is_empty())
        .collect();
    if tokens.is_empty() {
        None
    } else {
        Some(
            tokens
                .into_iter()
                .map(|tok| format!("\"{tok}\""))
                .collect::<Vec<_>>()
                .join(" "),
        )
    }
}

/// Converts arbitrary user search text into a syntax-safe FTS5 quoted-token OR query
/// (`"foo" OR "bar"`) used only when a syntax-malformed input yields zero strict-AND hits.
pub(crate) fn build_safe_fts5_or_query(raw: &str) -> Option<String> {
    let tokens: Vec<&str> = raw
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|tok| !tok.is_empty())
        .collect();
    if tokens.len() < 2 {
        None
    } else {
        Some(
            tokens
                .into_iter()
                .map(|tok| format!("\"{tok}\""))
                .collect::<Vec<_>>()
                .join(" OR "),
        )
    }
}

#[cfg(test)]
mod tests {
    use rusqlite::Connection;

    use super::{StoreDb, build_safe_fts5_query, read_pragmas};

    #[test]
    fn missing_db_never_creates_file() {
        let dir = tempfile::tempdir().expect("tempdir");
        let db_path = dir.path().join("obelisk.sqlite");
        let mut store_db = StoreDb::new(db_path.clone());
        assert!(store_db.connection().expect("connection check").is_none());
        assert!(!db_path.exists());
    }

    #[test]
    fn applies_readonly_wal_pragmas_and_reopens_on_replacement() {
        let dir = tempfile::tempdir().expect("tempdir");
        let db_path = dir.path().join("obelisk.sqlite");

        {
            let writer = Connection::open(&db_path).expect("create db");
            writer
                .execute_batch(
                    "PRAGMA journal_mode = WAL;
                     CREATE TABLE items (name TEXT);
                     INSERT INTO items (name) VALUES ('first');",
                )
                .expect("seed v1");
        }

        let mut store_db = StoreDb::new(db_path.clone());
        {
            let conn = store_db
                .connection()
                .expect("open readonly")
                .expect("db exists");
            let report = read_pragmas(conn).expect("read pragmas");
            assert_eq!(report.journal_mode, "wal");
            assert!(report.query_only);
            assert_eq!(report.busy_timeout_ms, 250);
            assert_eq!(report.cache_size_kib, -16000);
            assert_eq!(report.temp_store, 2);
            assert_eq!(report.mmap_size_bytes, 67_108_864);

            // Mutations must be rejected in read-only / query_only mode.
            assert!(conn.execute("INSERT INTO items VALUES ('x')", []).is_err());

            let matched: i64 = conn
                .query_row(
                    "SELECT catalogue_contains('Optimize WAL', NULL, 'feature/nsh', 'nsh')",
                    [],
                    |r| r.get(0),
                )
                .expect("catalogue_contains");
            assert_eq!(matched, 1);
        }

        // Atomically replace obelisk.sqlite via rename while StoreDb holds the old fd.
        let replacement = dir.path().join("obelisk.replacement.sqlite");
        {
            let writer2 = Connection::open(&replacement).expect("create replacement");
            writer2
                .execute_batch(
                    "PRAGMA journal_mode = WAL;
                     CREATE TABLE items (name TEXT);
                     INSERT INTO items (name) VALUES ('second');",
                )
                .expect("seed v2");
        }
        std::fs::rename(&replacement, &db_path).expect("atomic replace");
        store_db.refresh_if_needed();

        let conn2 = store_db
            .connection()
            .expect("reopen readonly")
            .expect("db exists");
        let value: String = conn2
            .query_row("SELECT name FROM items LIMIT 1", [], |r| r.get(0))
            .expect("read replaced db");
        assert_eq!(value, "second");
    }

    #[test]
    fn safe_fts5_query_quotes_alphanumeric_tokens() {
        assert_eq!(
            build_safe_fts5_query("foo-bar:baz \"unclosed"),
            Some("\"foo\" \"bar\" \"baz\" \"unclosed\"".to_string())
        );
        assert_eq!(
            build_safe_fts5_query("cache_size = -16000"),
            Some("\"cache\" \"size\" \"16000\"".to_string())
        );
        assert_eq!(build_safe_fts5_query("--- !!!"), None);
    }
}
