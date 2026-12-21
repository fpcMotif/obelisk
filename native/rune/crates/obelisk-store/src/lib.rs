// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

pub mod assemble;
pub mod conn;
pub mod fixture;
pub mod paths;
pub mod queries;
pub mod settings;
pub mod types;

pub use assemble::assemble_session_detail;
pub use conn::ObeliskStore;
pub use fixture::{FixtureSchemaMode, SeededFixture, seed_fixture_db};
pub use queries::{build_safe_fts_query, resolve_memory_body};
pub use settings::{
    FakeBuildRunner, ProcessBuildRunner, check_spotlight_marker, ensure_spotlight_marker,
    load_index_health_for_paths,
};
pub use types::*;

use std::fmt;
use std::path::PathBuf;

#[derive(Debug)]
pub enum StoreError {
    MissingDatabase(PathBuf),
    InvalidPaths(String),
    Sqlite(rusqlite::Error),
    Io(String),
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::MissingDatabase(p) => write!(f, "Obelisk database not found at {}", p.display()),
            Self::InvalidPaths(msg) => f.write_str(msg),
            Self::Sqlite(err) => write!(f, "SQLite error: {err}"),
            Self::Io(msg) => write!(f, "I/O error: {msg}"),
        }
    }
}

impl std::error::Error for StoreError {}

impl From<rusqlite::Error> for StoreError {
    fn from(err: rusqlite::Error) -> Self {
        Self::Sqlite(err)
    }
}

impl From<std::io::Error> for StoreError {
    fn from(err: std::io::Error) -> Self {
        Self::Io(err.to_string())
    }
}

pub type StoreResult<T> = Result<T, StoreError>;
