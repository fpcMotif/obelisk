// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use obelisk_store::{
    AssembledToolCall, CatalogueQuery, DiffLineKind, FormattedToolBody, FtsSearchQuery,
    MemoryBodySource, ObeliskReadStore, ObeliskStorageLayout, ResolvePathsError, SourceFilter,
    StorageEngine, StoreError, TimelineItemKind, ToolPresentationKind, ToolResultDetail,
    ensure_metadata_never_index, format_tool_body, metadata_never_index_path,
    resolve_obelisk_paths, reveal_path, warn_legacy_storage_ignored, watch_obelisk_wal,
};
use rusqlite::{Connection, params};
use tempfile::TempDir;

const UPSTREAM_SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

fn create_wal_db(dir: &Path, filename: &str) -> (PathBuf, Connection) {
    let db_path = dir.join(filename);
    let conn = Connection::open(&db_path).expect("open writable seed SQLite connection");
    let mode: String = conn
        .query_row("PRAGMA journal_mode = WAL;", [], |row| row.get(0))
        .expect("enable WAL journal mode");
    assert!(
        mode.eq_ignore_ascii_case("wal"),
        "expected WAL journal mode on seeded test database, got {mode}"
    );
    conn.execute_batch(UPSTREAM_SCHEMA_SQL)
        .expect("apply upstream packages/core/src/schema.sql");
    (db_path, conn)
}

fn env_map(pairs: &[(&str, &str)]) -> HashMap<String, String> {
    pairs
        .iter()
        .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
        .collect()
}

// ---------------------------------------------------------------------------
// 1. Path resolution (`resolve_obelisk_paths` & `warn_legacy_storage_ignored`)
// ---------------------------------------------------------------------------

#[test]
fn obelisk_home_has_highest_precedence_and_expands_leading_tilde() {
    let home = Path::new("/home/probe");
    let env = env_map(&[
        ("OBELISK_HOME", "~/portable/obelisk"),
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);

    let paths = resolve_obelisk_paths(home, &env, |p| p == Path::new("/home/probe/.obelisk"))
        .expect("resolve custom OBELISK_HOME with tilde");

    assert_eq!(paths.layout, ObeliskStorageLayout::Custom);
    assert_eq!(paths.config_dir, PathBuf::from("/home/probe/portable/obelisk"));
    assert_eq!(paths.data_dir, PathBuf::from("/home/probe/portable/obelisk"));
    assert_eq!(
        paths.settings_path,
        PathBuf::from("/home/probe/portable/obelisk/settings.json")
    );
    assert_eq!(
        paths.db_path,
        PathBuf::from("/home/probe/portable/obelisk/obelisk.sqlite")
    );
    assert_eq!(
        paths.writer_lock_path,
        PathBuf::from("/home/probe/portable/obelisk/writer.lock.sqlite")
    );
    assert_eq!(
        paths.recap_dir,
        PathBuf::from("/home/probe/portable/obelisk/recap")
    );

    let tilde_root = resolve_obelisk_paths(home, &env_map(&[("OBELISK_HOME", "~")]), |_| false)
        .expect("resolve bare tilde OBELISK_HOME");
    assert_eq!(tilde_root.layout, ObeliskStorageLayout::Custom);
    assert_eq!(tilde_root.data_dir, PathBuf::from("/home/probe"));
}

#[test]
fn obelisk_home_rejects_relative_path_with_actionable_error() {
    let home = Path::new("/home/probe");
    let err = resolve_obelisk_paths(home, &env_map(&[("OBELISK_HOME", "portable/obelisk")]), |_| {
        false
    })
    .expect_err("relative OBELISK_HOME must error");

    assert_eq!(err, ResolvePathsError::RelativeObeliskHome);
    assert_eq!(
        err.to_string(),
        "OBELISK_HOME must be an absolute path or begin with ~"
    );
}

#[test]
fn storage_environment_paths_preserve_trailing_whitespace_in_directory_names() {
    let home = Path::new("/home/probe");
    let custom = resolve_obelisk_paths(
        home,
        &env_map(&[("OBELISK_HOME", "/portable/obelisk ")]),
        |_| false,
    )
    .expect("resolve OBELISK_HOME with trailing space");
    assert_eq!(custom.data_dir, PathBuf::from("/portable/obelisk "));

    let xdg = resolve_obelisk_paths(
        home,
        &env_map(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config "),
            ("XDG_DATA_HOME", "/xdg/data "),
        ]),
        |_| false,
    )
    .expect("resolve XDG paths with trailing space");
    assert_eq!(xdg.config_dir, PathBuf::from("/xdg/config /obelisk"));
    assert_eq!(xdg.data_dir, PathBuf::from("/xdg/data /obelisk"));
}

#[test]
fn existing_legacy_directory_wins_over_opt_in_xdg_paths() {
    let home = Path::new("/home/probe");
    let env = env_map(&[
        ("OBELISK_HOME", "   "),
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);

    let paths = resolve_obelisk_paths(home, &env, |p| p == Path::new("/home/probe/.obelisk"))
        .expect("existing ~/.obelisk wins over XDG");

    assert_eq!(paths.layout, ObeliskStorageLayout::Legacy);
    assert_eq!(paths.config_dir, PathBuf::from("/home/probe/.obelisk"));
    assert_eq!(paths.data_dir, PathBuf::from("/home/probe/.obelisk"));
}

#[test]
fn obelisk_use_xdg_splits_settings_from_index_data_and_falls_back_on_relative_or_empty_xdg_vars() {
    let home = Path::new("/home/probe");
    let split = resolve_obelisk_paths(
        home,
        &env_map(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]),
        |_| false,
    )
    .expect("resolve explicit XDG paths");

    assert_eq!(split.layout, ObeliskStorageLayout::Xdg);
    assert_eq!(split.config_dir, PathBuf::from("/xdg/config/obelisk"));
    assert_eq!(split.data_dir, PathBuf::from("/xdg/data/obelisk"));
    assert_eq!(
        split.settings_path,
        PathBuf::from("/xdg/config/obelisk/settings.json")
    );
    assert_eq!(
        split.db_path,
        PathBuf::from("/xdg/data/obelisk/obelisk.sqlite")
    );
    assert_eq!(
        split.writer_lock_path,
        PathBuf::from("/xdg/data/obelisk/writer.lock.sqlite")
    );
    assert_eq!(split.recap_dir, PathBuf::from("/xdg/data/obelisk/recap"));

    let fallback = resolve_obelisk_paths(
        home,
        &env_map(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "relative/config"),
            ("XDG_DATA_HOME", ""),
        ]),
        |_| false,
    )
    .expect("resolve fallback XDG paths");
    assert_eq!(fallback.layout, ObeliskStorageLayout::Xdg);
    assert_eq!(
        fallback.config_dir,
        PathBuf::from("/home/probe/.config/obelisk")
    );
    assert_eq!(
        fallback.data_dir,
        PathBuf::from("/home/probe/.local/share/obelisk")
    );
}

#[test]
fn xdg_is_strictly_opt_in_with_1_and_true_keeps_legacy_layout() {
    let home = Path::new("/home/probe");
    let paths = resolve_obelisk_paths(
        home,
        &env_map(&[
            ("OBELISK_USE_XDG", "true"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]),
        |_| false,
    )
    .expect("OBELISK_USE_XDG=true keeps legacy layout");

    assert_eq!(paths.layout, ObeliskStorageLayout::Legacy);
    assert_eq!(paths.config_dir, PathBuf::from("/home/probe/.obelisk"));
    assert_eq!(paths.data_dir, PathBuf::from("/home/probe/.obelisk"));
}

#[test]
fn warn_legacy_storage_ignored_warns_only_for_non_legacy_layouts_when_claude_db_exists() {
    let home = Path::new("/home/probe");
    let custom_paths = resolve_obelisk_paths(
        home,
        &env_map(&[("OBELISK_HOME", "/portable/obelisk")]),
        |_| false,
    )
    .expect("resolve custom paths");

    let warning = warn_legacy_storage_ignored(&custom_paths, |p| p == custom_paths.legacy_db_path)
        .expect("custom layout must warn when ~/.claude/obelisk.sqlite exists");
    assert!(
        warning.contains("was not copied to the selected layout"),
        "unexpected warning text: {warning}"
    );
    assert!(
        warning.contains("https://github.com/tommy0103/obelisk#advanced-configuration"),
        "warning must link advanced-configuration docs: {warning}"
    );

    // Only ~/.obelisk existing without ~/.claude/obelisk.sqlite must NOT warn.
    assert_eq!(
        warn_legacy_storage_ignored(&custom_paths, |p| p == custom_paths.legacy_dir),
        None
    );

    // Legacy layout must NEVER warn even if ~/.claude/obelisk.sqlite exists.
    let legacy_paths =
        resolve_obelisk_paths(home, &HashMap::new(), |_| true).expect("resolve legacy paths");
    assert_eq!(
        warn_legacy_storage_ignored(&legacy_paths, |_| true),
        None
    );
}

// ---------------------------------------------------------------------------
// 2. Read-only WAL connection & Pragmas (`ObeliskReadStore::open_read_only`)
// ---------------------------------------------------------------------------

#[test]
fn open_read_only_missing_database_returns_not_found_without_creating_file_on_disk() {
    let temp = TempDir::new().expect("create temp dir");
    let missing_path = temp.path().join("does-not-exist.sqlite");

    let err = match ObeliskReadStore::open_read_only(&missing_path) {
        Ok(_) => panic!("opening a missing database path must fail"),
        Err(err) => err,
    };
    match err {
        StoreError::DatabaseNotFound(p) => assert_eq!(p, missing_path),
        other => panic!("expected StoreError::DatabaseNotFound, got {other:?}"),
    }
    assert!(
        !missing_path.exists(),
        "open_read_only must never create an empty database file on disk"
    );
}

#[test]
fn open_read_only_configures_wal_pragmas_and_rejects_sql_writes() {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, writer) = create_wal_db(temp.path(), "obelisk.sqlite");
    writer
        .execute(
            "INSERT INTO sessions (id, title, project, started_at, source)
             VALUES ('s1', 'Pragma Check', 'obelisk', '2026-06-10T10:00:00Z', 'claude')",
            [],
        )
        .expect("seed session");
    drop(writer);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open read-only store");
    let pragmas = store
        .pragma_diagnostics()
        .expect("query live pragma diagnostics");

    assert!(pragmas.read_only, "query_only / read_only must be enabled");
    assert!(
        pragmas.journal_mode.eq_ignore_ascii_case("wal"),
        "expected WAL journal_mode, got {}",
        pragmas.journal_mode
    );
    assert_eq!(pragmas.busy_timeout_ms, 250);
    assert_eq!(pragmas.cache_size, -16_000);
    assert_eq!(pragmas.temp_store, 2, "temp_store must be 2 (MEMORY)");
    assert!(
        pragmas.mmap_size > 0,
        "mmap_size should be positive, got {}",
        pragmas.mmap_size
    );

    let write_err = store
        .connection()
        .execute("DELETE FROM sessions", [])
        .expect_err("read-only connection must reject DELETE");
    let msg = write_err.to_string().to_lowercase();
    assert!(
        msg.contains("readonly") || msg.contains("read-only") || msg.contains("attempt to write"),
        "expected SQLite read-only error message, got: {write_err}"
    );
}

// ---------------------------------------------------------------------------
// 3. Sessions catalogue ordering, quiet partitioning, facets, and FTS search
// ---------------------------------------------------------------------------

fn seed_catalogue_fixture(conn: &Connection) {
    let sessions = [
        // Older started_at but newest ended_at -> effective timestamp 2026-06-10T15:00:00Z (1st)
        (
            "sess-ended-latest",
            Some("Migrate WAL reader"),
            Some("obelisk"),
            Some("/repo/obelisk"),
            Some("2026-06-10T08:00:00Z"),
            Some("2026-06-10T15:00:00Z"),
            Some("feat/gpui"),
            Some("claude"),
            12_i64,
        ),
        // Only started_at (no ended_at) -> effective timestamp 2026-06-10T13:00:00Z (2nd)
        (
            "sess-started-only",
            Some("Fix 100% cache_hit_rate"),
            Some("obelisk"),
            Some("/repo/obelisk"),
            Some("2026-06-10T13:00:00Z"),
            None,
            Some("fix/cache_hit"),
            Some("codex"),
            8_i64,
        ),
        // Decoy session to prove `%` and `_` in CatalogueQuery do NOT act as SQL LIKE wildcards
        // Effective timestamp 2026-06-10T12:30:00Z (3rd)
        (
            "sess-wildcard-decoy",
            Some("Fix 1000 cacheXhitYrate"),
            Some("zeta"),
            Some("/repo/zeta"),
            Some("2026-06-10T12:30:00Z"),
            None,
            Some("main"),
            Some("pi"),
            4_i64,
        ),
        // Tie-breaker pair at identical effective timestamp 2026-06-10T12:00:00Z:
        // DESC must order `sess-tie-z` before `sess-tie-a`; ASC must order `sess-tie-a` before `sess-tie-z`.
        (
            "sess-tie-a",
            Some("Tie Breaker Alpha"),
            Some("zeta"),
            Some("/repo/zeta"),
            Some("2026-06-10T11:00:00Z"),
            Some("2026-06-10T12:00:00Z"),
            Some("release_100%"),
            Some("kimi"),
            5_i64,
        ),
        (
            "sess-tie-z",
            Some("Tie Breaker Zulu"),
            Some("obelisk"),
            Some("/repo/obelisk"),
            Some("2026-06-10T12:00:00Z"),
            None,
            Some("main"),
            None, // NULL source -> defaults to 'claude'
            6_i64,
        ),
        // Quiet sessions (untitled NULL and empty string "")
        (
            "sess-quiet-null",
            None,
            Some("obelisk"),
            Some("/repo/obelisk"),
            Some("2026-06-10T16:00:00Z"),
            None,
            Some("main"),
            Some("claude"),
            1_i64,
        ),
        (
            "sess-quiet-empty",
            Some(""),
            Some("zeta"),
            Some("/repo/zeta"),
            Some("2026-06-10T14:00:00Z"),
            None,
            Some("main"),
            Some("codex"),
            0_i64,
        ),
    ];

    for (id, title, project, project_path, started_at, ended_at, branch, source, count) in sessions
    {
        conn.execute(
            "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, message_count, source)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![id, title, project, project_path, started_at, ended_at, branch, count, source],
        )
        .expect("insert catalogue session");
    }

    // Deep transcript message inside `sess-tie-a` whose term does NOT appear in any session metadata.
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('m-deep-fts', 'sess-tie-a', 'assistant', 'assistant', '2026-06-10T11:30:00Z',
                 'Verified quantum_merkle_proof invariant across persisted WAL frames.', 'text', 0, 'visible', 'kimi')",
        [],
    )
    .expect("insert deep visible transcript message");

    // Hidden message in `sess-wildcard-decoy` with same keyword must NOT match catalogue FTS search.
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('m-deep-hidden', 'sess-wildcard-decoy', 'assistant', 'assistant', '2026-06-10T12:31:00Z',
                 'Hidden quantum_merkle_proof envelope', 'text', 0, 'hidden', 'pi')",
        [],
    )
    .expect("insert hidden message");

    // Meta message in `sess-wildcard-decoy` must NOT match default catalogue FTS search.
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('m-deep-meta', 'sess-wildcard-decoy', 'user', 'user', '2026-06-10T12:32:00Z',
                 'Meta quantum_merkle_proof reminder', 'text', 1, 'visible', 'pi')",
        [],
    )
    .expect("insert meta message");
}

#[test]
fn catalogue_orders_by_coalesce_ended_started_and_deterministic_id_tiebreaker_and_partitions_quiet_sessions()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_catalogue_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    let desc_page = store
        .query_catalogue(&CatalogueQuery {
            quiet: false,
            descending: true,
            ..CatalogueQuery::default()
        })
        .expect("query titled descending");
    let desc_ids: Vec<&str> = desc_page.rows.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(desc_page.total, 5);
    assert_eq!(
        desc_ids,
        vec![
            "sess-ended-latest",
            "sess-started-only",
            "sess-wildcard-decoy",
            "sess-tie-z",
            "sess-tie-a",
        ],
        "descending catalogue must sort by COALESCE(ended_at, started_at) DESC, id DESC"
    );

    let asc_page = store
        .query_catalogue(&CatalogueQuery {
            quiet: false,
            descending: false,
            ..CatalogueQuery::default()
        })
        .expect("query titled ascending");
    let asc_ids: Vec<&str> = asc_page.rows.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(asc_page.total, 5);
    assert_eq!(
        asc_ids,
        vec![
            "sess-tie-a",
            "sess-tie-z",
            "sess-wildcard-decoy",
            "sess-started-only",
            "sess-ended-latest",
        ],
        "ascending catalogue must sort by COALESCE(ended_at, started_at) ASC, id ASC"
    );

    // Pagination slice preserves total count.
    let paged = store
        .query_catalogue(&CatalogueQuery {
            quiet: false,
            descending: true,
            offset: 1,
            limit: 2,
            ..CatalogueQuery::default()
        })
        .expect("query paginated slice");
    assert_eq!(paged.total, 5);
    assert_eq!(
        paged.rows.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(),
        vec!["sess-started-only", "sess-wildcard-decoy"]
    );

    // Quiet partition returns ONLY untitled (NULL or empty "") sessions.
    let quiet_page = store
        .query_catalogue(&CatalogueQuery {
            quiet: true,
            descending: true,
            ..CatalogueQuery::default()
        })
        .expect("query quiet sessions");
    assert_eq!(quiet_page.total, 2);
    assert_eq!(
        quiet_page
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-quiet-null", "sess-quiet-empty"]
    );
    assert!(
        quiet_page
            .rows
            .iter()
            .all(|s| s.title.as_deref().unwrap_or("").is_empty())
    );
}

#[test]
fn catalogue_filters_sources_projects_and_computes_facets_and_store_stats() {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_catalogue_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    // DefaultClaude includes both explicit 'claude' and NULL source (normalized to "claude").
    let claude_only = store
        .query_catalogue(&CatalogueQuery {
            source: SourceFilter::DefaultClaude,
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("query DefaultClaude");
    assert_eq!(
        claude_only
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-ended-latest", "sess-tie-z"]
    );
    assert!(claude_only.rows.iter().all(|s| s.source == "claude"));

    // Specific("codex")
    let codex_only = store
        .query_catalogue(&CatalogueQuery {
            source: SourceFilter::Specific("codex".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("query Specific(codex)");
    assert_eq!(
        codex_only
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-started-only"]
    );

    // Project filter
    let zeta_only = store
        .query_catalogue(&CatalogueQuery {
            source: SourceFilter::All,
            project: Some("zeta".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("query project zeta");
    assert_eq!(
        zeta_only
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-wildcard-decoy", "sess-tie-a"]
    );

    // Project facets
    let projects = store
        .list_projects(&SourceFilter::All)
        .expect("list_projects(All)");
    assert_eq!(projects.len(), 2);
    assert_eq!(projects[0].project, "obelisk");
    assert_eq!(projects[0].session_count, 4);
    assert_eq!(projects[1].project, "zeta");
    assert_eq!(projects[1].session_count, 3);

    let codex_projects = store
        .list_projects(&SourceFilter::Specific("codex".into()))
        .expect("list_projects(codex)");
    assert_eq!(codex_projects.len(), 2);
    assert!(codex_projects.iter().all(|p| p.session_count == 1));

    // Sources facets (NULL folded into "claude": 3 claude, 2 codex, 1 kimi, 1 pi)
    let sources = store.list_sources().expect("list_sources");
    let source_counts: HashMap<&str, usize> = sources
        .iter()
        .map(|s| (s.source.as_str(), s.session_count))
        .collect();
    assert_eq!(source_counts.get("claude"), Some(&3));
    assert_eq!(source_counts.get("codex"), Some(&2));
    assert_eq!(source_counts.get("kimi"), Some(&1));
    assert_eq!(source_counts.get("pi"), Some(&1));

    // Store stats
    let stats = store.store_stats().expect("store_stats");
    assert_eq!(stats.total_sessions, 7);
    assert_eq!(stats.titled_sessions, 5);
    assert_eq!(stats.quiet_sessions, 2);
    assert!(stats.db_bytes > 0);
}

#[test]
fn catalogue_search_matches_metadata_without_like_wildcard_leakage_and_deep_fts_transcript_content()
{
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_catalogue_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    // Literal `%` in title ("100%") and git_branch ("release_100%") must NOT match "1000"!
    let pct_hits = store
        .query_catalogue(&CatalogueQuery {
            query: Some("100%".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("catalogue search literal %");
    let pct_ids: Vec<&str> = pct_hits.rows.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(
        pct_ids,
        vec!["sess-started-only", "sess-tie-a"],
        "literal % must match title/git_branch containing 100% without matching 1000"
    );

    // Literal `_` in title ("cache_hit_rate") must NOT match "cacheXhitYrate"!
    let underscore_hits = store
        .query_catalogue(&CatalogueQuery {
            query: Some("cache_hit_rate".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("catalogue search literal _");
    assert_eq!(
        underscore_hits
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-started-only"]
    );

    // Deep transcript content via messages_fts matches only visible non-meta message in `sess-tie-a`.
    let deep_fts = store
        .query_catalogue(&CatalogueQuery {
            query: Some("quantum_merkle_proof".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("catalogue deep FTS search");
    assert_eq!(
        deep_fts
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-tie-a"]
    );

    // Unbalanced FTS syntax / operators in CatalogueQuery never error and fall back cleanly.
    let syntax_safe = store
        .query_catalogue(&CatalogueQuery {
            query: Some("quantum_merkle_proof() (\"merkle".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("catalogue search with broken FTS parentheses/quotes must not error");
    assert_eq!(
        syntax_safe
            .rows
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sess-tie-a"]
    );

    let operator_safe = store
        .query_catalogue(&CatalogueQuery {
            query: Some("sql() AND (".into()),
            quiet: false,
            ..CatalogueQuery::default()
        })
        .expect("catalogue search with dangling FTS boolean operator must not error");
    assert_eq!(operator_safe.total, 0);
}

// ---------------------------------------------------------------------------
// 4. FTS5 message search (`search_messages_fts`)
// ---------------------------------------------------------------------------

fn seed_fts_messages_fixture(conn: &Connection) {
    conn.execute(
        "INSERT INTO sessions (id, title, project, started_at, source)
         VALUES ('fts-s1', 'WAL Lock Investigation', 'obelisk', '2026-06-10T09:00:00Z', 'claude')",
        [],
    )
    .expect("insert fts-s1");
    conn.execute(
        "INSERT INTO sessions (id, title, project, started_at, source)
         VALUES ('fts-s2', 'CLI Build Pipeline', 'obelisk', '2026-06-10T10:00:00Z', 'codex')",
        [],
    )
    .expect("insert fts-s2");

    let messages = [
        // Dense BM25 match for "submodular"
        (
            "fts-m-dense",
            "fts-s1",
            "assistant",
            "2026-06-10T09:01:00Z",
            "submodular optimization uses submodular diminishing returns for submodular subset selection",
            0,
            "visible",
            "claude",
        ),
        // Sparse BM25 match for "submodular" in a much longer passage
        (
            "fts-m-sparse",
            "fts-s1",
            "assistant",
            "2026-06-10T09:02:00Z",
            "During general indexing housekeeping across twenty unrelated directories and configuration files we briefly noted one submodular property before moving on to completely different topics.",
            0,
            "visible",
            "claude",
        ),
        // Punctuation / dotted filename / hyphenated flags / SQL snippet
        (
            "fts-m-code",
            "fts-s2",
            "assistant",
            "2026-06-10T10:01:00Z",
            "Inspect writer.lock.sqlite when running foo-bar --build or debugging sql() query plans.",
            0,
            "visible",
            "codex",
        ),
        // Meta message (`is_meta = 1`)
        (
            "fts-m-meta",
            "fts-s1",
            "user",
            "2026-06-10T09:03:00Z",
            "Harness meta instruction mentioning sentinelmetatoken and submodular",
            1,
            "visible",
            "claude",
        ),
        // Inactive message (`visibility = 'inactive'`)
        (
            "fts-m-inactive",
            "fts-s1",
            "assistant",
            "2026-06-10T09:04:00Z",
            "Abandoned branch mentioning sentinelvisibilitytoken and submodular",
            0,
            "inactive",
            "claude",
        ),
        // Hidden message (`visibility = 'hidden'`)
        (
            "fts-m-hidden",
            "fts-s2",
            "user",
            "2026-06-10T10:02:00Z",
            "Transport envelope mentioning sentinelvisibilitytoken and writer.lock.sqlite",
            0,
            "hidden",
            "codex",
        ),
    ];

    for (uuid, sid, role, ts, text, is_meta, vis, src) in messages {
        conn.execute(
            "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
             VALUES (?1, ?2, ?3, ?3, ?4, ?5, 'text', ?6, ?7, ?8)",
            params![uuid, sid, role, ts, text, is_meta, vis, src],
        )
        .expect("insert FTS test message");
    }
}

#[test]
fn search_messages_fts_orders_by_bm25_rank_and_returns_guillemet_highlighted_snippets() {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_fts_messages_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    let hits = store
        .search_messages_fts(&FtsSearchQuery {
            query: "submodular".into(),
            ..FtsSearchQuery::default()
        })
        .expect("search submodular");

    assert_eq!(hits.len(), 2, "only visible non-meta matches should return");
    assert_eq!(hits[0].uuid, "fts-m-dense");
    assert_eq!(hits[1].uuid, "fts-m-sparse");
    assert!(
        hits[0].rank <= hits[1].rank,
        "FTS5 BM25 rank must be ordered ascending (more negative = better match): {} vs {}",
        hits[0].rank,
        hits[1].rank
    );
    assert!(
        hits[0].snippet.contains("«submodular»"),
        "expected «…» highlighted snippet, got: {}",
        hits[0].snippet
    );
    assert_eq!(
        hits[0].session_title.as_deref(),
        Some("WAL Lock Investigation")
    );
    assert_eq!(hits[0].session_project.as_deref(), Some("obelisk"));
    assert!(hits[0].text_length > 40);

    // Multi-term query
    let multi = store
        .search_messages_fts(&FtsSearchQuery {
            query: "submodular diminishing".into(),
            ..FtsSearchQuery::default()
        })
        .expect("multi-term search");
    assert_eq!(multi.len(), 1);
    assert_eq!(multi[0].uuid, "fts-m-dense");
}

#[test]
fn search_messages_fts_handles_punctuation_operators_and_hyphenated_identifiers_with_safe_fallback_or()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_fts_messages_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    for tricky_query in ["writer.lock.sqlite", "foo-bar --build", "sql() AND ("] {
        let hits = store
            .search_messages_fts(&FtsSearchQuery {
                query: tricky_query.into(),
                fallback_or: true,
                ..FtsSearchQuery::default()
            })
            .unwrap_or_else(|e| panic!("query {tricky_query:?} must not error: {e}"));
        assert!(
            hits.iter().any(|h| h.uuid == "fts-m-code"),
            "expected fts-m-code to match {tricky_query:?}, got {hits:?}"
        );
    }

    // Verify `fallback_or` rescues partial token matches when enabled and returns empty when disabled.
    let with_or = store
        .search_messages_fts(&FtsSearchQuery {
            query: "foo-bar --build nonexistent_token_xyz".into(),
            fallback_or: true,
            ..FtsSearchQuery::default()
        })
        .expect("search with fallback_or=true");
    assert_eq!(with_or.len(), 1);
    assert_eq!(with_or[0].uuid, "fts-m-code");

    let without_or = store
        .search_messages_fts(&FtsSearchQuery {
            query: "foo-bar --build nonexistent_token_xyz".into(),
            fallback_or: false,
            ..FtsSearchQuery::default()
        })
        .expect("search with fallback_or=false");
    assert!(without_or.is_empty());
}

#[test]
fn search_messages_fts_respects_include_meta_and_strictly_excludes_inactive_and_hidden_visibility()
{
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_fts_messages_fixture(&conn);
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    let default_meta = store
        .search_messages_fts(&FtsSearchQuery {
            query: "sentinelmetatoken".into(),
            include_meta: false,
            ..FtsSearchQuery::default()
        })
        .expect("search meta excluded");
    assert!(default_meta.is_empty());

    let included_meta = store
        .search_messages_fts(&FtsSearchQuery {
            query: "sentinelmetatoken".into(),
            include_meta: true,
            ..FtsSearchQuery::default()
        })
        .expect("search meta included");
    assert_eq!(included_meta.len(), 1);
    assert_eq!(included_meta[0].uuid, "fts-m-meta");
    assert!(included_meta[0].is_meta);

    // Inactive and hidden messages must NEVER be returned even when include_meta is true.
    let visibility_leak = store
        .search_messages_fts(&FtsSearchQuery {
            query: "sentinelvisibilitytoken".into(),
            include_meta: true,
            ..FtsSearchQuery::default()
        })
        .expect("search hidden/inactive");
    assert!(
        visibility_leak.is_empty(),
        "inactive and hidden messages must never appear in FTS results"
    );
}

// ---------------------------------------------------------------------------
// 5. ADR 0007 Session Detail Projection, Diffs/Tools, and Subagent Drilldown
// ---------------------------------------------------------------------------

fn seed_canonical_adr0007_graph(conn: &Connection, provider_source: &str) {
    conn.execute(
        "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, message_count, source)
         VALUES ('sess-adr0007', 'Canonical Seam Verification', 'obelisk', '/repo/obelisk',
                 '2026-06-10T10:00:00Z', '2026-06-10T10:05:00Z', 'main', 12, ?1)",
        params![provider_source],
    )
    .expect("insert canonical session");

    // 1. User prompt
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('01-user', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:01Z',
                 'Run the full audit.', 'text', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 01-user");

    // 2. Raw message text containing `<system-reminder>` tag with `is_meta = 0`:
    // ADR 0007 requires trusting `is_meta = 0` rather than parsing text heuristics!
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('02-not-meta', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:02Z',
                 '<system-reminder>not meta</system-reminder>', 'text', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 02-not-meta");

    // 3. Explicit canonical meta message (`is_meta = 1`)
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('03-canonical-meta', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:03Z',
                 'Canonical harness context', 'text', 1, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 03-canonical-meta");

    // 4. Non-visible messages (`inactive`, `hidden`, unknown future value) -> all must be omitted
    for (uuid, vis) in [
        ("04-inactive", "inactive"),
        ("04-hidden", "hidden"),
        ("04-future", "future_v9"),
    ] {
        conn.execute(
            "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
             VALUES (?1, 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:04Z',
                     'Must be omitted from timeline', 'text', 0, ?2, ?3)",
            params![uuid, vis, provider_source],
        )
        .expect("insert non-visible message");
    }

    // 5. `:think` child reasoning at the EXACT same timestamp (`10:00:05Z`) as `answer-1`
    // Note `"answer-1" < "answer-1:think"` lexicographically, so `answer-1` sorts first!
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('answer-1', 'sess-adr0007', 'assistant', 'assistant', NULL, '2026-06-10T10:00:05Z',
                 'Answer with attached child reasoning.', 'text', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert answer-1");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('answer-1:think', 'sess-adr0007', 'assistant', 'assistant', 'answer-1', '2026-06-10T10:00:05Z',
                 'Reasoning part linked via parent_uuid and :think suffix', 'thinking', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert answer-1:think");

    // 6. Leading consecutive `thinking` blocks + consecutive `tool_use` merging across an orphan `tool_result` + `Subagent` attachment
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('06-think-a', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:06Z',
                 'Step 1 reasoning', 'thinking', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 06-think-a");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('07-think-b', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:07Z',
                 'Step 2 reasoning', 'thinking', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 07-think-b");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('08-tool-edit', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:08Z',
                 '', 'tool_use', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 08-tool-edit");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('09-orphan-result', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:09Z',
                 '', 'tool_result', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 09-orphan-result");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('10-tool-agent', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:10Z',
                 '', 'tool_use', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 10-tool-agent");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('11-result-edit', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:11Z',
                 '', 'tool_result', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 11-result-edit");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('12-result-agent', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:12Z',
                 '', 'tool_result', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 12-result-agent");

    conn.execute(
        "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path)
         VALUES ('call-edit', '08-tool-edit', 'sess-adr0007', 'Edit', 'default',
                 '{\"file_path\":\"src/db.rs\",\"old_string\":\"let timeout = 0;\",\"new_string\":\"let timeout = 250;\"}', 'src/db.rs')",
        [],
    )
    .expect("insert call-edit");
    conn.execute(
        "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path)
         VALUES ('call-agent', '10-tool-agent', 'sess-adr0007', 'Agent', 'default',
                 '{\"description\":\"Inspect subagent\"}', NULL)",
        [],
    )
    .expect("insert call-agent");

    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
         VALUES ('missing-call', '09-orphan-result', 'sess-adr0007', 'orphaned failure', NULL, 1)",
        [],
    )
    .expect("insert orphan tool_result");
    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
         VALUES ('call-edit', '11-result-edit', 'sess-adr0007', 'Updated src/db.rs', 'src/db.rs', 0)",
        [],
    )
    .expect("insert call-edit result");
    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
         VALUES ('call-agent', '12-result-agent', 'sess-adr0007', 'Audit succeeded', NULL, 0)",
        [],
    )
    .expect("insert call-agent result");

    // Subagent with `total_tokens = NULL` -> must derive 700 tokens from agent-1's sidechain messages!
    conn.execute(
        "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
         VALUES ('agent-1', 'sess-adr0007', 'call-agent', 'reviewer', 'Inspect subagent', 1850, NULL)",
        [],
    )
    .expect("insert subagent agent-1");

    // User prompt starting the next turn so `13-skill-use` leads a Skill turn immediately followed
    // by `14-skill-doc` (`skill_instructions`) and `15-workflow-use` (`Workflow`), matching
    // `tests/session-detail-assembly.test.mjs` (`skillOnly` prevents Skill from merging with Workflow).
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('12b-user-next', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:12.500Z',
                 'Apply the obelisk skill and run verification workflow.', 'text', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 12b-user-next");

    // 7. Standalone `Skill` item + `skill_instructions` folded into `skill_md`
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('13-skill-use', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:13Z',
                 '', 'tool_use', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 13-skill-use");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('14-skill-doc', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:14Z',
                 '# Obelisk Skill\nUse bounded retrieval.', 'skill_instructions', 1, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 14-skill-doc");
    conn.execute(
        "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json)
         VALUES ('call-skill', '13-skill-use', 'sess-adr0007', 'Skill', 'skill', '{\"skill\":\"obelisk\"}')",
        [],
    )
    .expect("insert call-skill");

    // 8. `Workflow` item + `workflow_agents` attachment
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('15-workflow-use', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:00:15Z',
                 '', 'tool_use', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 15-workflow-use");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
         VALUES ('16-workflow-res', 'sess-adr0007', 'user', 'user', '2026-06-10T10:00:16Z',
                 '', 'tool_result', 0, 'visible', ?1)",
        params![provider_source],
    )
    .expect("insert 16-workflow-res");
    conn.execute(
        "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json)
         VALUES ('call-workflow', '15-workflow-use', 'sess-adr0007', 'Workflow', 'default', '{\"workflow\":\"ci-verify\"}')",
        [],
    )
    .expect("insert call-workflow");
    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error)
         VALUES ('call-workflow', '16-workflow-res', 'sess-adr0007', 'Workflow finished', 0)",
        [],
    )
    .expect("insert call-workflow result");
    conn.execute(
        "INSERT INTO workflows (run_id, session_id, parent_tool_use_id, workflow_name, status, duration_ms, total_tokens, agent_count)
         VALUES ('run-1', 'sess-adr0007', 'call-workflow', 'ci-verify', 'complete', 3200, 1450, 2)",
        [],
    )
    .expect("insert workflow run-1");
    conn.execute(
        "INSERT INTO workflow_agents (agent_id, run_id, session_id, phase, label, state, tokens, duration_ms)
         VALUES ('wf-agent-1', 'run-1', 'sess-adr0007', 'review', 'Reviewer', 'complete', 650, 1200)",
        [],
    )
    .expect("insert wf-agent-1");
    conn.execute(
        "INSERT INTO workflow_agents (agent_id, run_id, session_id, phase, label, state, tokens, duration_ms)
         VALUES ('wf-agent-2', 'run-1', 'sess-adr0007', 'verify', 'Verifier', 'complete', 800, 2000)",
        [],
    )
    .expect("insert wf-agent-2");

    // 9. Summaries across visibilities (`visible`, `inactive`, `hidden`, `future_v9`)
    for (id, vis) in [
        ("sum-visible", "visible"),
        ("sum-inactive", "inactive"),
        ("sum-hidden", "hidden"),
        ("sum-future", "future_v9"),
    ] {
        conn.execute(
            "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
             VALUES (?1, 'sess-adr0007', '2026-06-10T10:04:00Z', 'compact_boundary', ?1, ?2, 100, 25)",
            params![id, vis],
        )
        .expect("insert summary");
    }

    // 10. Sidechain messages for `agent-1` (`is_sidechain = 1`, `agent_id = 'agent-1'`)
    // Token sum on agent-1 = (300 + 120) + (200 + 80) = 700.
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
         VALUES ('ag1-01-prompt', 'sess-adr0007', 'user', 'user', '2026-06-10T10:01:01Z',
                 'Check read-only pragmas in db.rs', 'text', 0, 'visible', 1, 'agent-1', ?1)",
        params![provider_source],
    )
    .expect("insert ag1-01-prompt");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
         VALUES ('ag1-02-think', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:01:02Z',
                 'Inspecting query_only pragma', 'thinking', 0, 'visible', 1, 'agent-1', ?1)",
        params![provider_source],
    )
    .expect("insert ag1-02-think");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, input_tokens, output_tokens, source)
         VALUES ('ag1-03-answer', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:01:03Z',
                 'Verified query_only = ON.', 'text', 0, 'visible', 1, 'agent-1', 300, 120, ?1)",
        params![provider_source],
    )
    .expect("insert ag1-03-answer");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, input_tokens, output_tokens, source)
         VALUES ('ag1-04-tool', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:01:04Z',
                 '', 'tool_use', 0, 'visible', 1, 'agent-1', 200, 80, ?1)",
        params![provider_source],
    )
    .expect("insert ag1-04-tool");
    conn.execute(
        "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json)
         VALUES ('ag1-call-bash', 'ag1-04-tool', 'sess-adr0007', 'Bash', 'default', '{\"command\":\"cargo test\"}')",
        [],
    )
    .expect("insert ag1-call-bash");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
         VALUES ('ag1-05-res', 'sess-adr0007', 'user', 'user', '2026-06-10T10:01:05Z',
                 '', 'tool_result', 0, 'visible', 1, 'agent-1', ?1)",
        params![provider_source],
    )
    .expect("insert ag1-05-res");
    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error)
         VALUES ('ag1-call-bash', 'ag1-05-res', 'sess-adr0007', 'ok', 0)",
        [],
    )
    .expect("insert ag1-call-bash result");

    // Hidden & inactive sidechain messages for `agent-1` -> must NOT appear in `load_subagent_detail`
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
         VALUES ('ag1-06-hidden', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:01:06Z',
                 'Hidden sidechain envelope', 'text', 0, 'hidden', 1, 'agent-1', ?1)",
        params![provider_source],
    )
    .expect("insert ag1-06-hidden");
    conn.execute(
        "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, is_sidechain, agent_id, source)
         VALUES ('ag1-07-inactive', 'sess-adr0007', 'assistant', 'assistant', '2026-06-10T10:01:07Z',
                 'Superseded sidechain turn', 'text', 0, 'inactive', 1, 'agent-1', ?1)",
        params![provider_source],
    )
    .expect("insert ag1-07-inactive");
}

#[test]
fn adr0007_session_detail_produces_identical_timeline_projections_across_providers_and_trusts_canonical_fields()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (claude_db, claude_conn) = create_wal_db(temp.path(), "claude.sqlite");
    seed_canonical_adr0007_graph(&claude_conn, "claude");
    drop(claude_conn);

    let (codex_db, codex_conn) = create_wal_db(temp.path(), "codex.sqlite");
    seed_canonical_adr0007_graph(&codex_conn, "codex");
    drop(codex_conn);

    let claude_store = ObeliskReadStore::open_read_only(&claude_db).expect("open claude store");
    let codex_store = ObeliskReadStore::open_read_only(&codex_db).expect("open codex store");

    let claude_detail = claude_store
        .load_session_detail("sess-adr0007")
        .expect("load claude session detail");
    let codex_detail = codex_store
        .load_session_detail("sess-adr0007")
        .expect("load codex session detail");

    assert_eq!(
        claude_detail.session.as_ref().map(|s| s.source.as_str()),
        Some("claude")
    );
    assert_eq!(
        codex_detail.session.as_ref().map(|s| s.source.as_str()),
        Some("codex")
    );

    // Zero provider-specific branching: TimelineItem, AssembledMessage, WorkflowDetail, and SummaryDetail
    // projections must be 100% identical regardless of `source`.
    assert_eq!(claude_detail.items, codex_detail.items);
    assert_eq!(claude_detail.messages, codex_detail.messages);
    assert_eq!(claude_detail.workflows, codex_detail.workflows);
    assert_eq!(claude_detail.summaries, codex_detail.summaries);

    // Raw text `<system-reminder>not meta</system-reminder>` with `is_meta = 0` stays a normal Message!
    let raw_tag_item = claude_detail
        .items
        .iter()
        .find(|item| item.message_uuid == "02-not-meta")
        .expect("find 02-not-meta timeline item");
    assert_eq!(raw_tag_item.kind, TimelineItemKind::Message);
    assert!(!raw_tag_item.message.is_meta);
    assert_eq!(
        raw_tag_item.message.text.as_deref(),
        Some("<system-reminder>not meta</system-reminder>")
    );

    // Canonical `is_meta = 1` becomes `TimelineItemKind::Meta`.
    let meta_item = claude_detail
        .items
        .iter()
        .find(|item| item.message_uuid == "03-canonical-meta")
        .expect("find 03-canonical-meta timeline item");
    assert_eq!(meta_item.kind, TimelineItemKind::Meta);
    assert!(meta_item.message.is_meta);

    // Inactive, hidden, and unknown future visibility values are strictly omitted on messages and summaries.
    for omitted_uuid in [
        "04-inactive",
        "04-hidden",
        "04-future",
        "ag1-01-prompt",
        "ag1-03-answer",
    ] {
        assert!(
            claude_detail
                .items
                .iter()
                .all(|i| i.message_uuid != omitted_uuid),
            "message {omitted_uuid} must be excluded from main session timeline"
        );
    }
    assert_eq!(
        claude_detail
            .summaries
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        vec!["sum-visible"],
        "only visible summaries may be projected into session detail"
    );
}

#[test]
fn adr0007_session_detail_attaches_think_children_merges_tools_isolates_skills_embeds_workflows_and_derives_subagent_tokens()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_canonical_adr0007_graph(&conn, "claude");
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");
    let detail = store
        .load_session_detail("sess-adr0007")
        .expect("load session detail");

    // 1. `:think` child reasoning attached to `answer-1` despite identical timestamp
    assert!(
        detail
            .items
            .iter()
            .all(|i| i.message_uuid != "answer-1:think"),
        "answer-1:think must attach to answer-1 rather than render as a separate row"
    );
    let answer_1 = detail
        .items
        .iter()
        .find(|i| i.message_uuid == "answer-1")
        .expect("find answer-1");
    assert_eq!(answer_1.kind, TimelineItemKind::Message);
    assert_eq!(
        answer_1.message.thinking.as_deref(),
        Some("Reasoning part linked via parent_uuid and :think suffix")
    );

    // 2. Leading consecutive `thinking` blocks merged into merged `tool_use` batch across orphan `tool_result`
    assert!(
        detail
            .items
            .iter()
            .all(|i| i.message_uuid != "09-orphan-result"),
        "orphan tool_result must stay out of the timeline"
    );
    let merged_tools_item = detail
        .items
        .iter()
        .find(|i| i.message_uuid == "08-tool-edit")
        .expect("find merged tool batch anchored at 08-tool-edit");
    assert_eq!(
        merged_tools_item.message.thinking.as_deref(),
        Some("Step 1 reasoning\n\nStep 2 reasoning")
    );
    assert_eq!(
        merged_tools_item
            .message
            .tool_calls
            .iter()
            .map(|c| c.id.as_str())
            .collect::<Vec<_>>(),
        vec!["call-edit", "call-agent"],
        "consecutive assistant tool_use turns must merge cleanly even across an orphan tool_result"
    );
    assert_eq!(
        merged_tools_item.message.tool_calls[0]
            .result
            .as_ref()
            .map(|r| r.content.as_str()),
        Some("Updated src/db.rs")
    );

    // Subagent attached to `call-agent` with `total_tokens` derived from sidechain usage (300+120+200+80 = 700)
    let subagent = merged_tools_item.message.tool_calls[1]
        .subagent
        .as_ref()
        .expect("subagent attached to call-agent");
    assert_eq!(subagent.agent_id, "agent-1");
    assert_eq!(subagent.agent_type.as_deref(), Some("reviewer"));
    assert_eq!(subagent.duration_ms, Some(1850));
    assert_eq!(
        subagent.total_tokens,
        Some(700),
        "NULL subagents.total_tokens must be derived from sidechain message token usage"
    );

    // 3. `Skill` remains standalone (`TimelineItemKind::Skill`) with `skill_instructions` folded into `skill_md`
    let skill_item = detail
        .items
        .iter()
        .find(|i| i.message_uuid == "13-skill-use")
        .expect("find standalone Skill timeline item");
    assert_eq!(skill_item.kind, TimelineItemKind::Skill);
    assert_eq!(skill_item.message.tool_calls.len(), 1);
    assert_eq!(
        skill_item.message.tool_calls[0].presentation,
        ToolPresentationKind::Skill
    );
    assert_eq!(
        skill_item.message.skill_md.as_deref(),
        Some("# Obelisk Skill\nUse bounded retrieval.")
    );
    assert!(
        detail
            .items
            .iter()
            .all(|i| i.message_uuid != "14-skill-doc"),
        "skill_instructions row must fold into skill_md instead of emitting a separate timeline item"
    );

    // 4. `Workflow` item embeds `workflow_agents`
    let workflow_item = detail
        .items
        .iter()
        .find(|i| i.message_uuid == "15-workflow-use")
        .expect("find Workflow timeline item");
    assert_eq!(
        workflow_item.kind,
        TimelineItemKind::Workflow { call_index: 0 }
    );
    let wf = workflow_item.message.tool_calls[0]
        .workflow
        .as_ref()
        .expect("workflow attached to call-workflow");
    assert_eq!(wf.run_id, "run-1");
    assert_eq!(wf.workflow_name.as_deref(), Some("ci-verify"));
    assert_eq!(wf.agent_count, 2);
    assert_eq!(wf.agents.len(), 2);
    assert!(
        wf.agents
            .iter()
            .any(|a| a.agent_id == "wf-agent-1" && a.label.as_deref() == Some("Reviewer"))
    );
    assert!(
        wf.agents
            .iter()
            .any(|a| a.agent_id == "wf-agent-2" && a.label.as_deref() == Some("Verifier"))
    );
}

#[test]
fn adr0007_subagent_drilldown_assembles_visible_sidechain_timeline_and_excludes_main_and_hidden_messages()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    seed_canonical_adr0007_graph(&conn, "codex");
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");
    let subagent_items = store
        .load_subagent_detail("agent-1")
        .expect("load_subagent_detail(agent-1)");

    // Expected assembled sidechain items:
    // 1. `ag1-01-prompt` (user prompt)
    // 2. `ag1-03-answer` (assistant answer with `ag1-02-think` attached into `.thinking` AND `ag1-04-tool` merged into `.tool_calls`!)
    assert_eq!(subagent_items.len(), 2);
    assert_eq!(subagent_items[0].message_uuid, "ag1-01-prompt");
    assert_eq!(subagent_items[0].kind, TimelineItemKind::Message);

    assert_eq!(subagent_items[1].message_uuid, "ag1-03-answer");
    assert_eq!(
        subagent_items[1].message.thinking.as_deref(),
        Some("Inspecting query_only pragma")
    );
    assert_eq!(subagent_items[1].message.tool_calls.len(), 1);
    assert_eq!(subagent_items[1].message.tool_calls[0].id, "ag1-call-bash");
    assert_eq!(
        subagent_items[1].message.tool_calls[0]
            .result
            .as_ref()
            .map(|r| r.content.as_str()),
        Some("ok")
    );

    // Main-session messages and hidden/inactive sidechain messages must be absent.
    for forbidden in ["01-user", "answer-1", "ag1-06-hidden", "ag1-07-inactive"] {
        assert!(
            subagent_items.iter().all(|i| i.message_uuid != forbidden),
            "subagent drilldown must exclude {forbidden}"
        );
    }
}

#[test]
fn format_tool_body_renders_edit_line_diffs_bash_terminals_and_codex_exec_codeact_blocks() {
    // 1. `Edit` -> `FormattedToolBody::Diff` with exact additions, deletions, and 1-indexed line numbers
    let edit_call = AssembledToolCall {
        id: "tc-edit".into(),
        name: "Edit".into(),
        presentation: ToolPresentationKind::Default,
        input_json: Some(
            serde_json::json!({
                "file_path": "src/store.rs",
                "old_string": "fn open() {\n    legacy_open();\n}",
                "new_string": "fn open() {\n    read_only_open();\n    apply_pragmas();\n}"
            })
            .to_string(),
        ),
        arg_preview: "src/store.rs".into(),
        result: Some(ToolResultDetail {
            tool_use_id: "tc-edit".into(),
            message_uuid: "m-res-1".into(),
            session_id: "s1".into(),
            content: "File updated successfully".into(),
            file_path: Some("src/store.rs".into()),
            is_error: false,
        }),
        subagent: None,
        workflow: None,
    };

    match format_tool_body(&edit_call) {
        FormattedToolBody::Diff {
            diff,
            output_chip,
            is_error,
        } => {
            assert!(!is_error);
            assert_eq!(diff.file_path.as_deref(), Some("src/store.rs"));
            assert_eq!(diff.additions, 2);
            assert_eq!(diff.deletions, 1);
            assert_eq!(output_chip.as_deref(), Some("File updated successfully"));

            assert_eq!(diff.lines.len(), 5);
            assert_eq!(diff.lines[0].kind, DiffLineKind::Context);
            assert_eq!(diff.lines[0].old_no, Some(1));
            assert_eq!(diff.lines[0].new_no, Some(1));
            assert_eq!(diff.lines[0].text, "fn open() {");

            assert_eq!(diff.lines[1].kind, DiffLineKind::Del);
            assert_eq!(diff.lines[1].old_no, Some(2));
            assert_eq!(diff.lines[1].new_no, None);
            assert_eq!(diff.lines[1].text, "    legacy_open();");

            assert_eq!(diff.lines[2].kind, DiffLineKind::Add);
            assert_eq!(diff.lines[2].old_no, None);
            assert_eq!(diff.lines[2].new_no, Some(2));
            assert_eq!(diff.lines[2].text, "    read_only_open();");

            assert_eq!(diff.lines[3].kind, DiffLineKind::Add);
            assert_eq!(diff.lines[3].old_no, None);
            assert_eq!(diff.lines[3].new_no, Some(3));
            assert_eq!(diff.lines[3].text, "    apply_pragmas();");

            assert_eq!(diff.lines[4].kind, DiffLineKind::Context);
            assert_eq!(diff.lines[4].old_no, Some(3));
            assert_eq!(diff.lines[4].new_no, Some(4));
            assert_eq!(diff.lines[4].text, "}");
        }
        other => panic!("expected FormattedToolBody::Diff for Edit, got {other:?}"),
    }

    // 2. `Bash` -> `FormattedToolBody::Terminal`
    let bash_call = AssembledToolCall {
        id: "tc-bash".into(),
        name: "Bash".into(),
        presentation: ToolPresentationKind::Default,
        input_json: Some(
            serde_json::json!({
                "command": "cargo test -p obelisk-store",
                "description": "Run headless store tests"
            })
            .to_string(),
        ),
        arg_preview: "cargo test -p obelisk-store".into(),
        result: Some(ToolResultDetail {
            tool_use_id: "tc-bash".into(),
            message_uuid: "m-res-2".into(),
            session_id: "s1".into(),
            content: "test result: ok. 23 passed; 0 failed\n".into(),
            file_path: None,
            is_error: false,
        }),
        subagent: None,
        workflow: None,
    };

    match format_tool_body(&bash_call) {
        FormattedToolBody::Terminal {
            command,
            description,
            output,
            is_error,
        } => {
            assert_eq!(command, "cargo test -p obelisk-store");
            assert_eq!(description.as_deref(), Some("Run headless store tests"));
            assert_eq!(output, "test result: ok. 23 passed; 0 failed\n");
            assert!(!is_error);
        }
        other => panic!("expected FormattedToolBody::Terminal for Bash, got {other:?}"),
    }

    // 3. `exec` -> `FormattedToolBody::CodeAct`
    let exec_output = serde_json::json!([
        {
            "type": "input_text",
            "text": "Script completed with cell ID 42\nWall time 0.1 seconds\nOutput:\n"
        },
        {
            "type": "input_text",
            "text": "{\"exit_code\":0,\"ok\":true}"
        }
    ])
    .to_string();
    let exec_call = AssembledToolCall {
        id: "tc-exec".into(),
        name: "exec".into(),
        presentation: ToolPresentationKind::Default,
        input_json: Some(
            serde_json::to_string("const value = await tools.read();\nreturn value;")
                .expect("serialize exec source string"),
        ),
        arg_preview: "const value = await tools.read();".into(),
        result: Some(ToolResultDetail {
            tool_use_id: "tc-exec".into(),
            message_uuid: "m-res-3".into(),
            session_id: "s1".into(),
            content: exec_output,
            file_path: None,
            is_error: false,
        }),
        subagent: None,
        workflow: None,
    };

    match format_tool_body(&exec_call) {
        FormattedToolBody::CodeAct {
            source,
            status,
            cell_id,
            blocks,
            truncated,
        } => {
            assert_eq!(source, "const value = await tools.read();\nreturn value;");
            assert_eq!(status, "complete");
            assert_eq!(cell_id.as_deref(), Some("42"));
            assert!(!truncated);
            assert_eq!(blocks.len(), 1);
            let parsed_block: serde_json::Value =
                serde_json::from_str(&blocks[0]).expect("pretty JSON block in CodeAct output");
            assert_eq!(parsed_block, serde_json::json!({"exit_code": 0, "ok": true}));
            assert!(
                blocks[0].contains('\n'),
                "CodeAct JSON result block should be pretty-formatted across multiple lines: {}",
                blocks[0]
            );
        }
        other => panic!("expected FormattedToolBody::CodeAct for exec, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// 6. Memories Reads (Stage 1 `schema.sql` + Stage 3 Sync-Ready Columns)
// ---------------------------------------------------------------------------

#[test]
fn memories_stage1_schema_reads_local_markdown_falls_back_to_summary_partitions_archived_and_searches_fts_and_body()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk.sqlite");

    let active_md_path = temp.path().join("mem-active.md");
    let archived_md_path = temp.path().join("mem-archived.md");
    let deleted_md_path = temp.path().join("mem-deleted-from-disk.md");

    fs::write(
        &active_md_path,
        "# WAL Concurrency Note\nRead-only viewers must never acquire SQLITE_LOCK_RESERVED or block gpui_exclusivity_token.",
    )
    .expect("write active markdown memory");
    fs::write(
        &archived_md_path,
        "# Legacy Poll Note\nSuperseded polling implementation.",
    )
    .expect("write archived markdown memory");
    // Intentionally do NOT create `deleted_md_path` on disk to test `SummaryFallback`.

    conn.execute(
        "INSERT INTO sessions (id, title, project, started_at, source)
         VALUES ('mem-sess-1', 'Storage Architecture Session', 'obelisk', '2026-06-10T08:00:00Z', 'claude')",
        [],
    )
    .expect("insert origin session");

    conn.execute(
        "INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
         VALUES ('mem-active', 'mem-sess-1', 'obelisk', 'm1', 'm5', ?1, '[\"db.rs\"]',
                 'Summary about WAL readers', '2026-06-10T10:00:00Z', NULL, NULL)",
        params![active_md_path.to_string_lossy().as_ref()],
    )
    .expect("insert mem-active");

    conn.execute(
        "INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
         VALUES ('mem-missing-file', 'mem-sess-1', 'obelisk', 'm6', 'm9', ?1, NULL,
                 'Fallback summary when markdown file was removed', '2026-06-10T09:00:00Z', NULL, NULL)",
        params![deleted_md_path.to_string_lossy().as_ref()],
    )
    .expect("insert mem-missing-file");

    conn.execute(
        "INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
         VALUES ('mem-archived', 'mem-sess-1', 'obelisk', 'm0', 'm1', ?1, NULL,
                 'Archived polling memory', '2026-06-09T07:00:00Z', '2026-06-11T12:00:00Z', 'superseded')",
        params![archived_md_path.to_string_lossy().as_ref()],
    )
    .expect("insert mem-archived");
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open store");

    // 1. `list_memories(false)` returns only active memories ordered by created_at DESC, id DESC
    let active = store.list_memories(false).expect("list active memories");
    assert_eq!(
        active.iter().map(|m| m.id.as_str()).collect::<Vec<_>>(),
        vec!["mem-active", "mem-missing-file"]
    );

    assert_eq!(active[0].body_source, MemoryBodySource::LocalFile);
    assert!(active[0].body.contains("# WAL Concurrency Note"));
    assert_eq!(active[0].updated_at, "2026-06-10T10:00:00Z");
    assert_eq!(
        active[0].session_title.as_deref(),
        Some("Storage Architecture Session")
    );
    assert!(!active[0].content_hash.is_empty());
    assert!(!active[0].is_archived());

    // Deterministic content_hash across repeated calls
    let active_again = store
        .list_memories(false)
        .expect("list active memories again");
    assert_eq!(active[0].content_hash, active_again[0].content_hash);

    // Missing `.md` file falls back to `summary` with `MemoryBodySource::SummaryFallback`
    assert_eq!(active[1].body_source, MemoryBodySource::SummaryFallback);
    assert_eq!(
        active[1].body,
        "Fallback summary when markdown file was removed"
    );
    assert_eq!(active[1].updated_at, "2026-06-10T09:00:00Z");

    // 2. `list_memories(true)` includes archived memories with `updated_at == deleted_at`
    let all_memories = store
        .list_memories(true)
        .expect("list all memories including archived");
    assert_eq!(all_memories.len(), 3);
    let archived = all_memories
        .iter()
        .find(|m| m.id == "mem-archived")
        .expect("find mem-archived");
    assert!(archived.is_archived());
    assert_eq!(archived.updated_at, "2026-06-11T12:00:00Z");
    assert_eq!(archived.body_source, MemoryBodySource::LocalFile);

    // 3. `search_memories` matches BOTH via `memories_fts` (`summary` / `path`) AND via markdown `body`!
    let by_fts_summary = store
        .search_memories("Fallback summary", false)
        .expect("search memories via memories_fts summary");
    assert_eq!(
        by_fts_summary
            .iter()
            .map(|m| m.id.as_str())
            .collect::<Vec<_>>(),
        vec!["mem-missing-file"]
    );

    let by_disk_body = store
        .search_memories("gpui_exclusivity_token", false)
        .expect("search memories via markdown body read from disk");
    assert_eq!(
        by_disk_body
            .iter()
            .map(|m| m.id.as_str())
            .collect::<Vec<_>>(),
        vec!["mem-active"]
    );

    // Archived memory excluded when `include_archived = false` and included when `true`.
    assert!(
        store
            .search_memories("Superseded polling", false)
            .expect("search archived with include_archived=false")
            .is_empty()
    );
    assert_eq!(
        store
            .search_memories("Superseded polling", true)
            .expect("search archived with include_archived=true")
            .len(),
        1
    );

    // Store stats reflect active vs archived memory counts.
    let stats = store.store_stats().expect("store_stats with memories");
    assert_eq!(stats.active_memories, 2);
    assert_eq!(stats.archived_memories, 1);
}

#[test]
fn memories_stage3_sync_ready_columns_prefer_inline_sql_body_and_monotonic_updated_at_when_local_file_absent()
 {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, conn) = create_wal_db(temp.path(), "obelisk-sync.sqlite");

    conn.execute_batch(
        "ALTER TABLE memories ADD COLUMN body TEXT;
         ALTER TABLE memories ADD COLUMN updated_at TEXT;",
    )
    .expect("migrate Stage 3 sync-ready columns onto memories");

    conn.execute(
        "INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, body, updated_at)
         VALUES ('mem-synced-peer', NULL, 'obelisk',
                 '/Users/remote-peer/.obelisk/recap/nonexistent-on-this-machine.md',
                 'Short peer summary',
                 '2026-06-10T09:00:00Z',
                 NULL,
                 '# Synced Peer Memory\nFull inline markdown replicated across devices.',
                 '2026-06-14T19:45:00Z')",
        [],
    )
    .expect("insert synced peer memory");
    drop(conn);

    let store = ObeliskReadStore::open_read_only(&db_path).expect("open sync-ready store");
    let memories = store.list_memories(false).expect("list synced memories");

    assert_eq!(memories.len(), 1);
    assert_eq!(memories[0].id, "mem-synced-peer");
    assert_eq!(memories[0].body_source, MemoryBodySource::InlineColumn);
    assert_eq!(
        memories[0].body,
        "# Synced Peer Memory\nFull inline markdown replicated across devices."
    );
    assert_eq!(memories[0].updated_at, "2026-06-14T19:45:00Z");

    let hits = store
        .search_memories("replicated across devices", false)
        .expect("search inline synced memory body");
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].id, "mem-synced-peer");
}

// ---------------------------------------------------------------------------
// 7. WAL Live Watcher (`watch_obelisk_wal`) + Concurrent CLI Writer Non-Blocking
// ---------------------------------------------------------------------------

#[test]
fn wal_watcher_and_open_read_store_never_block_concurrent_cli_writer_and_observe_live_commits() {
    let temp = TempDir::new().expect("create temp dir");
    let (db_path, init_conn) = create_wal_db(temp.path(), "obelisk.sqlite");
    init_conn
        .execute(
            "INSERT INTO sessions (id, title, project, started_at, source)
             VALUES ('sess-initial', 'Initial Indexed Session', 'obelisk', '2026-06-10T09:00:00Z', 'claude')",
            [],
        )
        .expect("seed initial session");
    init_conn
        .execute(
            "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
             VALUES ('msg-init-1', 'sess-initial', 'user', 'user', '2026-06-10T09:00:01Z',
                     'Initial prompt', 'text', 0, 'visible', 'claude')",
            [],
        )
        .expect("seed initial message");
    drop(init_conn);

    // Open read-only viewer and populate its prepared-statement cache before the CLI writer runs.
    let store = ObeliskReadStore::open_read_only(&db_path).expect("open read-only store");
    let initial_page = store
        .query_catalogue(&CatalogueQuery::default())
        .expect("initial query_catalogue");
    assert_eq!(initial_page.total, 1);
    let _initial_detail = store
        .load_session_detail("sess-initial")
        .expect("initial load_session_detail");

    let (_watcher_handle, rx) =
        watch_obelisk_wal(&db_path, Duration::from_millis(60)).expect("start WAL live watcher");

    // Allow macOS FSEvents CFRunLoop stream registration and initial seed journal flush to drain.
    std::thread::sleep(Duration::from_millis(300));
    while rx.try_recv().is_ok() {}

    // Simulate concurrent `obelisk --build` CLI writer acquiring an IMMEDIATE write transaction
    // with zero busy-wait tolerance while `store` remains open in the same process.
    let cli_writer = Connection::open(&db_path).expect("open concurrent CLI writer");
    cli_writer
        .busy_timeout(Duration::from_millis(0))
        .expect("set zero busy_timeout to prove zero write-lock contention");
    cli_writer
        .execute_batch(
            "BEGIN IMMEDIATE;
             INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source)
             VALUES ('sess-live-cli', 'Live Streamed CLI Session', 'obelisk',
                     '2026-06-10T11:00:00Z', '2026-06-10T11:01:00Z', 1, 'codex');
             INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
             VALUES ('msg-live-cli', 'sess-live-cli', 'assistant', 'assistant', '2026-06-10T11:00:30Z',
                     'Live WAL commit observed without blocking CLI writer', 'text', 0, 'visible', 'codex');
             COMMIT;",
        )
        .expect("CLI BEGIN IMMEDIATE -> INSERT -> COMMIT must succeed immediately while viewer is open");

    let _: (i64, i64, i64) = cli_writer
        .query_row("PRAGMA wal_checkpoint(PASSIVE);", [], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })
        .expect("PASSIVE WAL checkpoint must succeed alongside read-only viewer");
    drop(cli_writer);

    let watch_event = rx
        .recv_timeout(Duration::from_secs(4))
        .expect("WAL watcher must emit WalWatchEvent promptly after live CLI commit");
    assert!(
        !watch_event.changed_paths.is_empty(),
        "WalWatchEvent must report changed WAL/DB paths"
    );

    // Already-open `ObeliskReadStore` immediately sees the newly committed session and FTS row.
    let updated_page = store
        .query_catalogue(&CatalogueQuery::default())
        .expect("re-query catalogue on open store");
    assert_eq!(updated_page.total, 2);
    assert_eq!(updated_page.rows[0].id, "sess-live-cli");

    let live_fts = store
        .search_messages_fts(&FtsSearchQuery {
            query: "blocking CLI writer".into(),
            ..FtsSearchQuery::default()
        })
        .expect("search newly committed message via FTS");
    assert_eq!(live_fts.len(), 1);
    assert_eq!(live_fts[0].uuid, "msg-live-cli");
}

// ---------------------------------------------------------------------------
// 8. Settings Ops (`.metadata_never_index` & safe reveal)
// ---------------------------------------------------------------------------

#[test]
fn ensure_metadata_never_index_creates_spotlight_marker_idempotently_and_reveal_rejects_missing_target()
 {
    let temp = TempDir::new().expect("create temp dir");
    let data_dir = temp.path().join("nested").join("obelisk-data");
    let expected_marker = metadata_never_index_path(&data_dir);
    assert_eq!(expected_marker, data_dir.join(".metadata_never_index"));
    assert!(!expected_marker.exists());

    let first =
        ensure_metadata_never_index(&data_dir).expect("first ensure_metadata_never_index call");
    assert_eq!(first, expected_marker);
    assert!(expected_marker.is_file());

    let second = ensure_metadata_never_index(&data_dir)
        .expect("second idempotent ensure_metadata_never_index call");
    assert_eq!(second, expected_marker);
    assert!(expected_marker.is_file());

    let missing_target = data_dir.join("missing-bundle.app");
    assert!(
        reveal_path(&missing_target).is_err(),
        "reveal_path must fail cleanly when target path does not exist"
    );
}
