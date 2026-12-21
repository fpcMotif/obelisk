// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::os::raw::c_int;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use rusqlite::functions::FunctionFlags;
use rusqlite::{Connection, ErrorCode, OpenFlags};

use crate::types::{
    MemorySchemaCaps, ObeliskPaths, PragmaSnapshot, StoreOpenConfig, WalChangeStamp,
};
use crate::{StoreError, StoreResult};

const SQLITE_READONLY_CANTINIT: c_int = 1544;

pub(crate) fn wal_sidecar_path(db_path: &Path) -> PathBuf {
    let mut wal_os = db_path.as_os_str().to_os_string();
    wal_os.push("-wal");
    PathBuf::from(wal_os)
}

fn percent_encode_sqlite_uri_path(path: &Path) -> String {
    let raw = path.to_string_lossy();
    let mut encoded = String::with_capacity(raw.len() + 16);
    for byte in raw.as_bytes() {
        match *byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' | b':' => {
                encoded.push(*byte as char)
            }
            b => {
                use std::fmt::Write as _;
                let _ = write!(&mut encoded, "%{b:02X}");
            }
        }
    }
    encoded
}

fn configure_read_only_connection(
    conn: &Connection,
    config: StoreOpenConfig,
) -> rusqlite::Result<()> {
    conn.set_prepared_statement_cache_capacity(config.stmt_cache_capacity);
    // Do NOT run PRAGMA journal_mode = WAL on the read-only viewer handle:
    // journal_mode is persisted in the DB file header by the writer, and running
    // it on a read-only connection fails with SQLITE_READONLY on DELETE-mode DBs.
    let pragma_batch = format!(
        "PRAGMA busy_timeout = {};
         PRAGMA query_only = ON;
         PRAGMA cache_size = {};
         PRAGMA temp_store = MEMORY;
         PRAGMA mmap_size = {};",
        config.busy_timeout_ms, config.cache_size_kib, config.mmap_size_bytes,
    );
    conn.execute_batch(&pragma_batch)?;

    register_scalar_functions(conn)?;
    Ok(())
}

fn register_scalar_functions(conn: &Connection) -> rusqlite::Result<()> {
    conn.create_scalar_function(
        "catalogue_contains",
        4,
        FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let needle = ctx.get_raw(3).as_str_or_null()?.unwrap_or("");
            if needle.is_empty() {
                return Ok(1i64);
            }
            let needle_lower = needle.to_lowercase();
            for idx in 0..3 {
                if let Some(hay) = ctx.get_raw(idx).as_str_or_null()?
                    && hay.to_lowercase().contains(&needle_lower)
                {
                    return Ok(1i64);
                }
            }
            Ok(0i64)
        },
    )?;

    conn.create_scalar_function(
        "memory_contains",
        6,
        FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let needle = ctx.get_raw(5).as_str_or_null()?.unwrap_or("").trim();
            if needle.is_empty() {
                return Ok(1i64);
            }
            let needle_lower = needle.to_lowercase();
            let mut fields_lower = Vec::with_capacity(5);
            for idx in 0..5 {
                if let Some(hay) = ctx.get_raw(idx).as_str_or_null()?
                    && !hay.is_empty()
                {
                    let lowered = hay.to_lowercase();
                    if lowered.contains(&needle_lower) {
                        return Ok(1i64);
                    }
                    fields_lower.push(lowered);
                }
            }
            let words: Vec<&str> = needle_lower.split_whitespace().collect();
            if words.len() > 1
                && words
                    .iter()
                    .all(|w| fields_lower.iter().any(|field| field.contains(w)))
            {
                return Ok(1i64);
            }
            Ok(0i64)
        },
    )?;

    Ok(())
}

fn probe_sqlite_master(conn: &Connection) -> rusqlite::Result<()> {
    match conn.query_row("SELECT 1 FROM sqlite_master LIMIT 1", [], |_| Ok(())) {
        Ok(()) | Err(rusqlite::Error::QueryReturnedNoRows) => Ok(()),
        Err(err) => Err(err),
    }
}

pub(crate) fn detect_memory_schema_caps(conn: &Connection) -> rusqlite::Result<MemorySchemaCaps> {
    let mut caps = MemorySchemaCaps::default();
    let mut stmt = conn.prepare("PRAGMA table_info(memories)")?;
    let cols: Vec<String> = stmt
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<Result<_, _>>()?;
    if cols.is_empty() {
        return Ok(caps);
    }
    caps.has_memories_table = true;
    caps.has_body_col = cols.iter().any(|c| c == "body");
    caps.has_updated_at_col = cols.iter().any(|c| c == "updated_at");
    caps.has_memories_fts = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'memories_fts'",
            [],
            |_| Ok(true),
        )
        .unwrap_or(false);
    Ok(caps)
}

pub(crate) fn read_change_stamp_for(
    conn: &Connection,
    db_path: &Path,
) -> rusqlite::Result<WalChangeStamp> {
    let data_version: i64 = conn.query_row("PRAGMA data_version", [], |r| r.get(0))?;
    let db_len = std::fs::metadata(db_path).map(|m| m.len()).unwrap_or(0);
    let wal_path = wal_sidecar_path(db_path);
    let (wal_len, wal_mtime_ns) = match std::fs::metadata(&wal_path) {
        Ok(meta) => {
            let ns = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_nanos() as i128)
                .unwrap_or(0);
            (meta.len(), ns)
        }
        Err(_) => (0, 0),
    };
    Ok(WalChangeStamp {
        data_version,
        db_len,
        wal_len,
        wal_mtime_ns,
    })
}

pub struct ObeliskStore {
    pub(crate) paths: ObeliskPaths,
    pub(crate) config: StoreOpenConfig,
    pub(crate) conn: Connection,
    pub(crate) caps: MemorySchemaCaps,
    pub(crate) last_stamp: WalChangeStamp,
}

impl ObeliskStore {
    pub fn open_default() -> StoreResult<Self> {
        let paths = ObeliskPaths::resolve_from_process().map_err(StoreError::InvalidPaths)?;
        Self::open_with_paths(paths, StoreOpenConfig::default())
    }

    pub fn open_path(db_path: impl AsRef<Path>, config: StoreOpenConfig) -> StoreResult<Self> {
        let paths = ObeliskPaths::from_explicit_db_path(db_path.as_ref());
        Self::open_with_paths(paths, config)
    }

    pub fn open_with_paths(paths: ObeliskPaths, config: StoreOpenConfig) -> StoreResult<Self> {
        if !paths.db_path.exists() {
            return Err(StoreError::MissingDatabase(paths.db_path));
        }

        let base_flags = OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let mut conn = match Connection::open_with_flags(&paths.db_path, base_flags) {
            Ok(c) => c,
            Err(rusqlite::Error::SqliteFailure(err, _))
                if err.code == ErrorCode::CannotOpen && !paths.db_path.exists() =>
            {
                return Err(StoreError::MissingDatabase(paths.db_path));
            }
            Err(err) => return Err(StoreError::Sqlite(err)),
        };

        if let Err(err) =
            configure_read_only_connection(&conn, config).and_then(|()| probe_sqlite_master(&conn))
        {
            let cant_init_readonly = matches!(
                &err,
                rusqlite::Error::SqliteFailure(ffi_err, _)
                    if ffi_err.extended_code.get() == SQLITE_READONLY_CANTINIT
            );
            if cant_init_readonly && !wal_sidecar_path(&paths.db_path).exists() {
                drop(conn);
                let uri = format!(
                    "file:{}?immutable=1",
                    percent_encode_sqlite_uri_path(&paths.db_path)
                );
                let uri_flags = base_flags | OpenFlags::SQLITE_OPEN_URI;
                conn = Connection::open_with_flags(uri, uri_flags)?;
                configure_read_only_connection(&conn, config)?;
                probe_sqlite_master(&conn)?;
            } else {
                return Err(StoreError::Sqlite(err));
            }
        }

        let caps = detect_memory_schema_caps(&conn)?;
        let last_stamp = read_change_stamp_for(&conn, &paths.db_path)?;

        Ok(Self {
            paths,
            config,
            conn,
            caps,
            last_stamp,
        })
    }

    pub fn paths(&self) -> &ObeliskPaths {
        &self.paths
    }

    pub fn db_path(&self) -> &Path {
        &self.paths.db_path
    }

    pub fn open_config(&self) -> StoreOpenConfig {
        self.config
    }

    pub fn memory_schema_caps(&self) -> MemorySchemaCaps {
        self.caps
    }

    pub fn pragma_snapshot(&self) -> StoreResult<PragmaSnapshot> {
        let busy_timeout_ms: i64 = self
            .conn
            .query_row("PRAGMA busy_timeout", [], |r| r.get(0))?;
        let query_only_raw: i64 = self.conn.query_row("PRAGMA query_only", [], |r| r.get(0))?;
        let cache_size_kib: i64 = self.conn.query_row("PRAGMA cache_size", [], |r| r.get(0))?;
        let temp_store: i64 = self.conn.query_row("PRAGMA temp_store", [], |r| r.get(0))?;
        let mmap_size_bytes: i64 = self
            .conn
            .query_row("PRAGMA mmap_size", [], |r| r.get(0))
            .unwrap_or(0);
        let journal_mode: String = self
            .conn
            .query_row("PRAGMA journal_mode", [], |r| r.get::<_, String>(0))
            .map(|s| s.to_ascii_lowercase())?;

        Ok(PragmaSnapshot {
            busy_timeout_ms,
            query_only: query_only_raw != 0,
            cache_size_kib,
            temp_store,
            mmap_size_bytes,
            journal_mode,
        })
    }

    pub fn read_change_stamp(&self) -> StoreResult<WalChangeStamp> {
        Ok(read_change_stamp_for(&self.conn, &self.paths.db_path)?)
    }

    pub fn has_external_changes(&mut self) -> StoreResult<bool> {
        let current = self.read_change_stamp()?;
        if current != self.last_stamp {
            self.last_stamp = current;
            Ok(true)
        } else {
            Ok(false)
        }
    }

    #[allow(unsafe_code)]
    pub fn trim_memory(&self, drop_prepared_statements: bool) {
        if drop_prepared_statements {
            self.conn.flush_prepared_statement_cache();
        }
        // SAFETY: `self.conn.handle()` is a live `*mut sqlite3` owned exclusively
        // by `&self.conn` (`!Sync`), and `sqlite3_db_release_memory` is safe to call
        // between statement steps on an open connection.
        unsafe {
            rusqlite::ffi::sqlite3_db_release_memory(self.conn.handle());
        }
    }

    #[allow(unsafe_code)]
    pub fn cache_used_bytes(&self) -> i64 {
        let mut current: c_int = 0;
        let mut highwater: c_int = 0;
        // SAFETY: `self.conn.handle()` is a live `*mut sqlite3` owned exclusively
        // by `&self.conn`, and `current`/`highwater` are valid stack pointers.
        let rc = unsafe {
            rusqlite::ffi::sqlite3_db_status(
                self.conn.handle(),
                rusqlite::ffi::SQLITE_DBSTATUS_CACHE_USED,
                &mut current,
                &mut highwater,
                0,
            )
        };
        if rc == rusqlite::ffi::SQLITE_OK {
            i64::from(current)
        } else {
            0
        }
    }
}
