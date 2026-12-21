// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use obelisk_store::{
    BuildCommandRunner, CatalogueQuery, FakeBuildRunner, FixtureSchemaMode, MemoryScope,
    ObeliskPaths, ObeliskStorageLayout, ObeliskStore, PayloadPolicy, ProcessBuildRunner,
    RawMessageRow, RawToolCallRow, RawToolResultRow, ResolvedMemoryBody, SessionDetailInput,
    StoreError, StoreOpenConfig, SummaryRow, ToolPresentation, WorkflowAgentRow, WorkflowRow,
    assemble_session_detail, check_spotlight_marker, ensure_spotlight_marker,
    load_index_health_for_paths, resolve_memory_body, seed_fixture_db,
};
use rusqlite::Connection;

static NEXT_TEMP_ID: AtomicU64 = AtomicU64::new(1);

struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn new(prefix: &str) -> Self {
        let base = std::env::temp_dir();
        let pid = std::process::id();
        let seq = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let raw_dir = base.join(format!("obelisk-store-{prefix}-{pid}-{nanos}-{seq}"));
        fs::create_dir_all(&raw_dir).expect("create isolated temp dir");
        let canonical = fs::canonicalize(&raw_dir).unwrap_or(raw_dir);
        Self { path: canonical }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

#[test]
fn paths_respect_obelisk_home_legacy_precedence_and_opt_in_xdg() {
    let home = Path::new("/home/probe");

    // 1. OBELISK_HOME has highest precedence and expands leading `~` or `~/`.
    let env_custom = HashMap::from([
        ("OBELISK_HOME", "~/portable/obelisk"),
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);
    let paths = ObeliskPaths::resolve(
        home,
        |k| env_custom.get(k).copied(),
        |p| p == Path::new("/home/probe/.obelisk"),
    )
    .expect("resolve custom OBELISK_HOME");
    assert_eq!(paths.layout, ObeliskStorageLayout::Custom);
    assert_eq!(paths.config_dir, Path::new("/home/probe/portable/obelisk"));
    assert_eq!(paths.data_dir, Path::new("/home/probe/portable/obelisk"));
    assert_eq!(
        paths.settings_path,
        Path::new("/home/probe/portable/obelisk/settings.json")
    );
    assert_eq!(
        paths.db_path,
        Path::new("/home/probe/portable/obelisk/obelisk.sqlite")
    );
    assert_eq!(
        paths.writer_lock_path,
        Path::new("/home/probe/portable/obelisk/writer.lock.sqlite")
    );
    assert_eq!(
        paths.recap_dir,
        Path::new("/home/probe/portable/obelisk/recap")
    );
    assert_eq!(
        paths.spotlight_marker_path,
        Path::new("/home/probe/portable/obelisk/.metadata_never_index")
    );

    // Bare `~` expands directly to home.
    let env_bare_tilde = HashMap::from([("OBELISK_HOME", "~")]);
    let bare = ObeliskPaths::resolve(home, |k| env_bare_tilde.get(k).copied(), |_| false)
        .expect("resolve bare tilde");
    assert_eq!(bare.data_dir, Path::new("/home/probe"));

    // 2. Relative OBELISK_HOME (including `~otheruser/...`) is rejected with exact message.
    for invalid in ["portable/obelisk", "~otheruser/obelisk"] {
        let env_rel = HashMap::from([("OBELISK_HOME", invalid)]);
        let err = ObeliskPaths::resolve(home, |k| env_rel.get(k).copied(), |_| false)
            .expect_err("relative OBELISK_HOME must error");
        assert_eq!(err, "OBELISK_HOME must be an absolute path or begin with ~");
    }

    // 3. Existing `~/.obelisk` wins over opt-in `OBELISK_USE_XDG=1`.
    let env_xdg = HashMap::from([
        ("OBELISK_HOME", "   "),
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);
    let legacy_wins = ObeliskPaths::resolve(
        home,
        |k| env_xdg.get(k).copied(),
        |p| p == Path::new("/home/probe/.obelisk"),
    )
    .expect("existing legacy dir wins");
    assert_eq!(legacy_wins.layout, ObeliskStorageLayout::Legacy);
    assert_eq!(legacy_wins.config_dir, Path::new("/home/probe/.obelisk"));
    assert_eq!(legacy_wins.data_dir, Path::new("/home/probe/.obelisk"));

    // 4. `OBELISK_USE_XDG=1` splits config and data when `~/.obelisk` does not exist.
    let xdg = ObeliskPaths::resolve(home, |k| env_xdg.get(k).copied(), |_| false)
        .expect("opt-in XDG layout");
    assert_eq!(xdg.layout, ObeliskStorageLayout::Xdg);
    assert_eq!(xdg.config_dir, Path::new("/xdg/config/obelisk"));
    assert_eq!(xdg.data_dir, Path::new("/xdg/data/obelisk"));
    assert_eq!(
        xdg.settings_path,
        Path::new("/xdg/config/obelisk/settings.json")
    );
    assert_eq!(xdg.db_path, Path::new("/xdg/data/obelisk/obelisk.sqlite"));
    assert_eq!(
        xdg.spotlight_marker_path,
        Path::new("/xdg/data/obelisk/.metadata_never_index")
    );

    // 5. Missing, relative, or tilde XDG directories fall back to per-user defaults.
    let env_xdg_rel = HashMap::from([
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "relative/config"),
        ("XDG_DATA_HOME", "~/unexpanded-tilde"),
    ]);
    let xdg_fallback = ObeliskPaths::resolve(home, |k| env_xdg_rel.get(k).copied(), |_| false)
        .expect("XDG relative fallback");
    assert_eq!(
        xdg_fallback.config_dir,
        Path::new("/home/probe/.config/obelisk")
    );
    assert_eq!(
        xdg_fallback.data_dir,
        Path::new("/home/probe/.local/share/obelisk")
    );

    // 6. Non-"1" values of OBELISK_USE_XDG keep the legacy default.
    let env_xdg_true = HashMap::from([("OBELISK_USE_XDG", "true")]);
    let not_xdg = ObeliskPaths::resolve(home, |k| env_xdg_true.get(k).copied(), |_| false)
        .expect("non-1 OBELISK_USE_XDG");
    assert_eq!(not_xdg.layout, ObeliskStorageLayout::Legacy);
    assert_eq!(not_xdg.data_dir, Path::new("/home/probe/.obelisk"));

    // 7. Trailing whitespace in directory names is preserved verbatim.
    let env_ws_custom = HashMap::from([("OBELISK_HOME", "/portable/obelisk ")]);
    let ws_custom = ObeliskPaths::resolve(home, |k| env_ws_custom.get(k).copied(), |_| false)
        .expect("whitespace custom path");
    assert_eq!(ws_custom.data_dir, Path::new("/portable/obelisk "));

    let env_ws_xdg = HashMap::from([
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config "),
        ("XDG_DATA_HOME", "/xdg/data "),
    ]);
    let ws_xdg = ObeliskPaths::resolve(home, |k| env_ws_xdg.get(k).copied(), |_| false)
        .expect("whitespace XDG path");
    assert_eq!(ws_xdg.config_dir, Path::new("/xdg/config /obelisk"));
    assert_eq!(ws_xdg.data_dir, Path::new("/xdg/data /obelisk"));
}

#[test]
fn readonly_open_never_creates_missing_db_and_rejects_writes_across_wal_states() {
    let tmp = TempDirGuard::new("conn");

    // 1. Missing DB must return MissingDatabase and create zero files on disk.
    let missing_path = tmp.path().join("absent").join("obelisk.sqlite");
    let err = match ObeliskStore::open_path(&missing_path, StoreOpenConfig::default()) {
        Ok(_) => panic!("opening missing DB must fail"),
        Err(err) => err,
    };
    assert!(matches!(err, StoreError::MissingDatabase(_)));
    assert!(!missing_path.exists());

    // 2. Fresh DELETE-mode DB opens cleanly without PRAGMA journal_mode = WAL failing.
    let delete_db_path = tmp.path().join("delete-mode.sqlite");
    {
        let writer = Connection::open(&delete_db_path).expect("create DELETE-mode DB");
        writer
            .execute_batch(obelisk_store::fixture::CORE_SCHEMA_SQL)
            .expect("apply schema in DELETE mode");
    }
    let delete_store = ObeliskStore::open_path(&delete_db_path, StoreOpenConfig::default())
        .expect("open DELETE-mode DB read-only");
    let delete_pragmas = delete_store.pragma_snapshot().expect("pragma snapshot");
    assert_eq!(delete_pragmas.busy_timeout_ms, 250);
    assert!(delete_pragmas.query_only);
    assert_eq!(delete_pragmas.cache_size_kib, -16_000);
    assert_eq!(delete_pragmas.temp_store, 2);
    assert!(delete_pragmas.mmap_size_bytes > 0);
    assert_eq!(delete_pragmas.journal_mode, "delete");

    // 3. Cleanly closed WAL DB (no live writer) + concurrent WAL writer change detection.
    let seeded = seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended)
        .expect("seed WAL fixture");
    let mut store =
        ObeliskStore::open_path(&seeded.db_path, StoreOpenConfig::default()).expect("open WAL DB");
    let wal_pragmas = store.pragma_snapshot().expect("WAL pragma snapshot");
    assert_eq!(wal_pragmas.journal_mode, "wal");
    assert!(wal_pragmas.query_only);
    assert_eq!(wal_pragmas.busy_timeout_ms, 250);
    assert_eq!(wal_pragmas.cache_size_kib, -16_000);
    assert_eq!(wal_pragmas.temp_store, 2);
    assert_eq!(wal_pragmas.mmap_size_bytes, 268_435_456);

    assert!(!store.has_external_changes().expect("initial change check"));

    // Active concurrent WAL writer commits a new session while reader stays open.
    let writer = Connection::open(&seeded.db_path).expect("open concurrent writer");
    writer
        .execute(
            "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
             VALUES ('live-wal-session', 'Live concurrent WAL commit', '-Users-dev-obelisk', '/Users/dev/obelisk',
                     '2026-11-27T00:00:00.000Z', '2026-11-27T00:01:00.000Z', 'claude', 1)",
            [],
        )
        .expect("commit concurrent WAL row");

    assert!(
        store
            .has_external_changes()
            .expect("detect external WAL commit")
    );
    assert!(
        !store
            .has_external_changes()
            .expect("second check without new commit is false")
    );

    let cat = store
        .load_catalogue(&CatalogueQuery::default())
        .expect("reload catalogue after concurrent WAL commit");
    assert_eq!(cat.sessions[0].id, "live-wal-session");

    assert!(store.cache_used_bytes() >= 0);
    store.trim_memory(false);
    store.trim_memory(true);
    drop(writer);
    drop(store);

    // 4. Cleanly closed WAL DB inside a read-only 0555 directory (immutable=1 URI fallback).
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;

        let ro_home = tmp.path().join("ro snapshot dir");
        let ro_seeded =
            seed_fixture_db(&ro_home, FixtureSchemaMode::StockCoreSchema).expect("seed ro fixture");
        // Ensure clean checkpoint with no lingering -wal/-shm sidecars before locking directory.
        let mut wal_os = ro_seeded.db_path.as_os_str().to_os_string();
        wal_os.push("-wal");
        let mut shm_os = ro_seeded.db_path.as_os_str().to_os_string();
        shm_os.push("-shm");
        let _ = fs::remove_file(Path::new(&wal_os));
        let _ = fs::remove_file(Path::new(&shm_os));

        fs::set_permissions(&ro_seeded.db_path, fs::Permissions::from_mode(0o444))
            .expect("chmod 0444 db");
        fs::set_permissions(&ro_seeded.obelisk_dir, fs::Permissions::from_mode(0o555))
            .expect("chmod 0555 dir");

        let ro_result = ObeliskStore::open_path(&ro_seeded.db_path, StoreOpenConfig::default());

        // Restore write permissions before any assertions so cleanup always succeeds.
        let _ = fs::set_permissions(&ro_seeded.obelisk_dir, fs::Permissions::from_mode(0o755));
        let _ = fs::set_permissions(&ro_seeded.db_path, fs::Permissions::from_mode(0o644));

        let ro_store = ro_result.expect("open WAL DB from 0555 read-only directory");
        let snap = ro_store
            .load_catalogue(&CatalogueQuery::default())
            .expect("query immutable fallback DB");
        assert_eq!(snap.sessions.len(), 4);
    }
}

#[test]
fn catalogue_orders_ties_deterministically_and_filters_by_project_source_quiet_and_search() {
    let tmp = TempDirGuard::new("catalogue");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::StockCoreSchema).expect("seed fixture");
    let store =
        ObeliskStore::open_path(&seeded.db_path, StoreOpenConfig::default()).expect("open store");

    let snap = store
        .load_catalogue(&CatalogueQuery::default())
        .expect("load default catalogue");
    let ids: Vec<&str> = snap.sessions.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(
        ids,
        vec![
            "d2510000-0000-4000-8000-000000000001",
            "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
            "pi:7f3a9c12:tool-probe",
            "kimi:session-native-1",
        ]
    );
    assert_eq!(snap.quiet_count, 1);
    assert_eq!(snap.total_session_count, 5);
    assert_eq!(snap.projects.len(), 3);
    assert_eq!(snap.projects[0].display_label, "obelisk");
    assert_eq!(snap.sources.len(), 4);

    // Ascending sort flips both timestamp and ID tie-breaker.
    let asc = store
        .load_catalogue(&CatalogueQuery {
            sort_desc: false,
            ..CatalogueQuery::default()
        })
        .expect("load ascending catalogue");
    let asc_ids: Vec<&str> = asc.sessions.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(
        asc_ids,
        vec![
            "kimi:session-native-1",
            "pi:7f3a9c12:tool-probe",
            "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
            "d2510000-0000-4000-8000-000000000001",
        ]
    );

    // Including quiet sessions reveals `quiet-untitled-001`.
    let with_quiet = store
        .load_catalogue(&CatalogueQuery {
            include_quiet: true,
            ..CatalogueQuery::default()
        })
        .expect("load catalogue with quiet");
    assert_eq!(with_quiet.sessions.len(), 5);
    let quiet_row = with_quiet
        .sessions
        .iter()
        .find(|s| s.id == "quiet-untitled-001")
        .expect("find quiet session");
    assert!(quiet_row.is_quiet);
    assert_eq!(quiet_row.display_title(), "Untitled session");

    // Project + source filters.
    let pi_only = store
        .load_catalogue(&CatalogueQuery {
            source: Some("pi".to_string()),
            project: Some("-Users-dev-rune-bench".to_string()),
            ..CatalogueQuery::default()
        })
        .expect("filter by source and project");
    assert_eq!(pi_only.sessions.len(), 1);
    assert_eq!(pi_only.sessions[0].id, "pi:7f3a9c12:tool-probe");
    assert_eq!(pi_only.sessions[0].project_label(), "rune-bench");

    // Search in catalogue combines FTS5 message hits AND metadata (`title`, `project`, `git_branch`) hits.
    let msg_search = store
        .load_catalogue(&CatalogueQuery {
            search: Some("SQLITE_BUSY_SNAPSHOT".to_string()),
            ..CatalogueQuery::default()
        })
        .expect("catalogue FTS search");
    assert_eq!(msg_search.sessions.len(), 1);
    assert_eq!(
        msg_search.sessions[0].id,
        "d2510000-0000-4000-8000-000000000001"
    );
    assert!(!msg_search.fts_hits.is_empty());

    let branch_search = store
        .load_catalogue(&CatalogueQuery {
            search: Some("feat/wire-v15".to_string()),
            ..CatalogueQuery::default()
        })
        .expect("catalogue branch metadata search");
    assert_eq!(branch_search.sessions.len(), 1);
    assert_eq!(branch_search.sessions[0].id, "kimi:session-native-1");
}

#[test]
fn fts_search_escapes_hyphenated_queries_and_omits_meta_inactive_and_hidden_messages() {
    let tmp = TempDirGuard::new("fts");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::StockCoreSchema).expect("seed fixture");
    let store =
        ObeliskStore::open_path(&seeded.db_path, StoreOpenConfig::default()).expect("open store");

    let snap_hits = store
        .search_messages_fts("SQLITE_BUSY_SNAPSHOT", None, None, 20)
        .expect("search SQLITE_BUSY_SNAPSHOT");
    assert_eq!(snap_hits.len(), 1);
    assert_eq!(snap_hits[0].message_uuid, "c1-u1");
    assert!(snap_hits[0].snippet.contains('«') && snap_hits[0].snippet.contains('»'));

    for hyphenated in ["sqlite-probe", "utf-8"] {
        let hits = store
            .search_messages_fts(hyphenated, None, None, 20)
            .expect("hyphenated FTS query must not throw syntax error");
        assert_eq!(hits.len(), 1, "expected 1 hit for {hyphenated}");
        assert_eq!(
            hits[0].session_id,
            "codex:019e8951-3e7d-7343-a3e3-05bff48a317d"
        );
    }

    // Malformed FTS5 syntax (unbalanced quotes, colons, pure punctuation) degrades safely.
    let quote_hits = store
        .search_messages_fts("\"unterminated rusqlite", None, None, 20)
        .expect("unbalanced quote fallback");
    assert!(!quote_hits.is_empty());
    let punct_hits = store
        .search_messages_fts("::: --- ???", None, None, 20)
        .expect("pure punctuation query");
    assert!(punct_hits.is_empty());

    // Multi-word zero-hit query falls back to OR matching with best BM25 match ranked first.
    let or_hits = store
        .search_messages_fts("diagnose nonexistenttokenxyz", None, None, 20)
        .expect("multi-word OR fallback");
    assert_eq!(or_hits.len(), 1);
    assert_eq!(or_hits[0].message_uuid, "c1-u1");

    let ranked_or_hits = store
        .search_messages_fts("SQLITE_BUSY_SNAPSHOT nonexistenttokenxyz", None, None, 20)
        .expect("ranked multi-token OR fallback");
    assert!(!ranked_or_hits.is_empty());
    assert_eq!(ranked_or_hits[0].message_uuid, "c1-u1");

    // Default retrieval MUST exclude is_meta=1, visibility='hidden', and visibility='inactive'.
    for excluded_token in [
        "meta_only_reminder_token",
        "hidden_secret_envelope_token",
        "superseded_branch_token_omega",
    ] {
        let hits = store
            .search_messages_fts(excluded_token, None, None, 20)
            .expect("search excluded token");
        assert!(
            hits.is_empty(),
            "token `{excluded_token}` must be excluded from default FTS search, got {hits:?}"
        );
        let cat = store
            .load_catalogue(&CatalogueQuery {
                search: Some(excluded_token.to_string()),
                include_quiet: true,
                ..CatalogueQuery::default()
            })
            .expect("catalogue search excluded token");
        assert!(
            cat.sessions.is_empty() && cat.fts_hits.is_empty(),
            "token `{excluded_token}` must not surface in catalogue search"
        );
    }
}

#[test]
fn session_detail_assembler_matches_adr0007_across_providers_and_bounded_payloads() {
    let tmp = TempDirGuard::new("detail");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::StockCoreSchema).expect("seed fixture");
    let store =
        ObeliskStore::open_path(&seeded.db_path, StoreOpenConfig::default()).expect("open store");

    // 1. Claude session: thinking merge, rowid-ordered tool calls, error detection, subagent link,
    // standalone Skill with skill_md, Workflow with 2 workflow_agents, and visible summary.
    let claude = store
        .load_session_detail("d2510000-0000-4000-8000-000000000001", PayloadPolicy::Full)
        .expect("load claude detail")
        .expect("claude session exists");

    let msg_uuids: Vec<&str> = claude.messages.iter().map(|m| m.uuid.as_str()).collect();
    assert_eq!(
        msg_uuids,
        vec![
            "c1-u1",
            "c1-rem1",
            "c1-a1",
            "c1-u2",
            "c1-tu-skill",
            "c1-tu-wf"
        ]
    );
    assert!(claude.messages[1].is_meta);
    assert_eq!(claude.messages[1].harness_kind.as_deref(), Some("reminder"));

    let c1_a1 = &claude.messages[2];
    assert_eq!(
        c1_a1.thinking.as_deref(),
        Some("Checking packages/core/src/db.ts and schema.sql before proposing changes.")
    );
    let call_names: Vec<&str> = c1_a1.tool_calls.iter().map(|c| c.name.as_str()).collect();
    // Source rowid order is Edit, Bash, Agent (NOT alphabetical Agent, Bash, Edit!).
    assert_eq!(call_names, vec!["Edit", "Bash", "Agent"]);
    assert!(!c1_a1.tool_calls[0].has_error());
    assert!(c1_a1.tool_calls[1].has_error());
    assert_eq!(
        c1_a1.tool_calls[2]
            .subagent
            .as_ref()
            .map(|s| s.agent_id.as_str()),
        Some("c1-subagent-reviewer")
    );
    assert_eq!(
        c1_a1.tool_calls[2]
            .subagent
            .as_ref()
            .map(|s| s.message_count),
        Some(2)
    );

    // Subagent sidechain messages load via `load_subagent_detail` using the exact same seam.
    let sub_detail = store
        .load_subagent_detail("c1-subagent-reviewer", PayloadPolicy::Full)
        .expect("load subagent detail");
    assert_eq!(sub_detail.messages.len(), 2);
    assert!(
        sub_detail.messages[1]
            .text
            .as_deref()
            .unwrap_or("")
            .contains("Verified messages_fts_ai")
    );

    // Standalone Skill keeps `presentation == Skill` and folds `skill_instructions` into `skill_md`.
    let skill_msg = &claude.messages[4];
    assert_eq!(skill_msg.tool_calls.len(), 1);
    assert_eq!(
        skill_msg.tool_calls[0].presentation,
        ToolPresentation::Skill
    );
    assert!(
        skill_msg
            .skill_md
            .as_deref()
            .unwrap_or("")
            .starts_with("# Adapter Review Skill")
    );

    // Workflow attaches `run-review-1` with its 2 `workflow_agents`.
    let wf_msg = &claude.messages[5];
    let wf = wf_msg.tool_calls[0]
        .workflow
        .as_ref()
        .expect("attached workflow");
    assert_eq!(wf.run_id, "run-review-1");
    assert_eq!(wf.agent_count, 2);
    assert_eq!(wf.agents.len(), 2);
    assert_eq!(wf.agents[0].agent_id, "wf-agent-1");
    assert_eq!(wf.agents[1].agent_id, "wf-agent-2");
    assert_eq!(claude.summaries.len(), 1);

    // 2. Codex session: hidden row excluded, same-timestamp `:think` child attached to `cx-a1`,
    // and `apply_patch` tool call + result folded onto `cx-a1`.
    let codex = store
        .load_session_detail(
            "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
            PayloadPolicy::Full,
        )
        .expect("load codex detail")
        .expect("codex session exists");
    let cx_uuids: Vec<&str> = codex.messages.iter().map(|m| m.uuid.as_str()).collect();
    assert_eq!(cx_uuids, vec!["cx-u1", "cx-a1"]);
    assert_eq!(
        codex.messages[1].thinking.as_deref(),
        Some("Bundled SQLite compiles FTS5 deterministically without system version drift.")
    );
    assert_eq!(codex.messages[1].tool_calls.len(), 1);
    assert_eq!(codex.messages[1].tool_calls[0].name, "apply_patch");
    assert!(codex.messages[1].tool_calls[0].result.is_some());

    // 3. Pi session: `inactive` message and `inactive` summary omitted, `visible` summary kept.
    let pi = store
        .load_session_detail("pi:7f3a9c12:tool-probe", PayloadPolicy::Full)
        .expect("load pi detail")
        .expect("pi session exists");
    let pi_uuids: Vec<&str> = pi.messages.iter().map(|m| m.uuid.as_str()).collect();
    assert_eq!(pi_uuids, vec!["pi-u1", "pi-a1"]);
    assert_eq!(pi.summaries.len(), 1);
    assert_eq!(pi.summaries[0].id, "pi-sum-visible");

    // 4. BoundedInline truncation + on-demand full payload retrieval + ADR 0010 subagent token null-fill.
    {
        let writer = Connection::open(&seeded.db_path).expect("open writer for extra probes");
        writer
            .execute(
                "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
                 VALUES ('null-tokens-agent', 'd2510000-0000-4000-8000-000000000001', NULL, 'probe', 'Null token derivation', 100, NULL)",
                [],
            )
            .expect("insert null-token subagent");
        writer
            .execute(
                "INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, is_sidechain, agent_id, input_tokens, output_tokens, source)
                 VALUES ('nt-m1', 'd2510000-0000-4000-8000-000000000001', 'assistant', '2026-11-26T10:03:00.000Z', 'assistant', 'ok', 'text', 0, 'visible', 1, 'null-tokens-agent', 125, 75, 'claude')",
                [],
            )
            .expect("insert usage-bearing sidechain message");
    }

    let bounded = store
        .load_session_detail(
            "d2510000-0000-4000-8000-000000000001",
            PayloadPolicy::BoundedInline {
                max_inline_bytes: 32,
            },
        )
        .expect("load bounded detail")
        .expect("claude session exists");
    let edit_call = &bounded.messages[2].tool_calls[0];
    assert!(edit_call.is_truncated_preview);
    assert!(edit_call.input_total_bytes > 32);
    assert!(edit_call.input_json.as_deref().unwrap_or("").len() <= 32);

    let full_input = store
        .load_tool_call_full_input("c1-call-edit")
        .expect("load full tool call input")
        .expect("edit input exists");
    assert_eq!(full_input.len(), edit_call.input_total_bytes);

    let full_result = store
        .load_tool_result_full_content("c1-call-bash")
        .expect("load full tool result")
        .expect("bash result exists");
    assert!(full_result.contains("SQLITE_BUSY_SNAPSHOT"));

    let full_text = store
        .load_message_full_text("c1-u1")
        .expect("load full message text")
        .expect("c1-u1 text exists");
    assert!(full_text.contains("mmap_size = 268435456"));

    let derived_sa = bounded
        .subagents
        .iter()
        .find(|s| s.agent_id == "null-tokens-agent")
        .expect("find null-tokens-agent");
    assert_eq!(derived_sa.total_tokens, Some(200));

    // 5. Direct `assemble_session_detail` invariants: unknown visibility excluded, orphan empty
    // tool_result omitted without breaking assistant merging, and zero raw-text heuristics.
    let synthetic = assemble_session_detail(SessionDetailInput {
        session: None,
        messages: vec![
            RawMessageRow {
                uuid: "m-raw-tag".to_string(),
                session_id: "s".to_string(),
                message_type: Some("user".to_string()),
                parent_uuid: None,
                timestamp: Some("2026-06-10T10:00:00Z".to_string()),
                role: Some("user".to_string()),
                text: Some(
                    "<system-reminder>not meta unless adapter says so</system-reminder>"
                        .to_string(),
                ),
                content_type: Some("text".to_string()),
                is_meta: false,
                visibility: Some("visible".to_string()),
                model: None,
                is_sidechain: false,
                agent_id: None,
                input_tokens: None,
                output_tokens: None,
                cwd: None,
                skill: None,
                turn_duration_ms: None,
                source: None,
                harness_kind: None,
            },
            RawMessageRow {
                uuid: "m-future-vis".to_string(),
                session_id: "s".to_string(),
                message_type: Some("user".to_string()),
                parent_uuid: None,
                timestamp: Some("2026-06-10T10:00:01Z".to_string()),
                role: Some("user".to_string()),
                text: Some("future visibility state".to_string()),
                content_type: Some("text".to_string()),
                is_meta: false,
                visibility: Some("future-state".to_string()),
                model: None,
                is_sidechain: false,
                agent_id: None,
                input_tokens: None,
                output_tokens: None,
                cwd: None,
                skill: None,
                turn_duration_ms: None,
                source: None,
                harness_kind: None,
            },
            RawMessageRow {
                uuid: "m-ans".to_string(),
                session_id: "s".to_string(),
                message_type: Some("assistant".to_string()),
                parent_uuid: None,
                timestamp: Some("2026-06-10T10:00:02Z".to_string()),
                role: Some("assistant".to_string()),
                text: Some("answer".to_string()),
                content_type: Some("text".to_string()),
                is_meta: false,
                visibility: None,
                model: None,
                is_sidechain: false,
                agent_id: None,
                input_tokens: None,
                output_tokens: None,
                cwd: None,
                skill: None,
                turn_duration_ms: None,
                source: None,
                harness_kind: None,
            },
            RawMessageRow {
                uuid: "m-orphan-tr".to_string(),
                session_id: "s".to_string(),
                message_type: Some("user".to_string()),
                parent_uuid: None,
                timestamp: Some("2026-06-10T10:00:03Z".to_string()),
                role: Some("user".to_string()),
                text: Some(String::new()),
                content_type: Some("tool_result".to_string()),
                is_meta: false,
                visibility: Some("visible".to_string()),
                model: None,
                is_sidechain: false,
                agent_id: None,
                input_tokens: None,
                output_tokens: None,
                cwd: None,
                skill: None,
                turn_duration_ms: None,
                source: None,
                harness_kind: None,
            },
            RawMessageRow {
                uuid: "m-tu".to_string(),
                session_id: "s".to_string(),
                message_type: Some("assistant".to_string()),
                parent_uuid: None,
                timestamp: Some("2026-06-10T10:00:04Z".to_string()),
                role: Some("assistant".to_string()),
                text: Some(String::new()),
                content_type: Some("tool_use".to_string()),
                is_meta: false,
                visibility: Some("visible".to_string()),
                model: None,
                is_sidechain: false,
                agent_id: None,
                input_tokens: None,
                output_tokens: None,
                cwd: None,
                skill: None,
                turn_duration_ms: None,
                source: None,
                harness_kind: None,
            },
        ],
        tool_calls: vec![RawToolCallRow {
            id: "call-1".to_string(),
            message_uuid: "m-tu".to_string(),
            session_id: "s".to_string(),
            name: Some("Read".to_string()),
            presentation: Some("default".to_string()),
            input_json: Some("{}".to_string()),
            input_total_bytes: 2,
            is_truncated_preview: false,
            file_path: None,
        }],
        tool_results: vec![RawToolResultRow {
            tool_use_id: "missing-call".to_string(),
            message_uuid: String::new(),
            session_id: "s".to_string(),
            content: Some("orphan".to_string()),
            content_total_bytes: 6,
            is_truncated_preview: false,
            file_path: None,
            is_error: true,
        }],
        subagents: Vec::new(),
        workflows: vec![WorkflowRow {
            run_id: "wf-1".to_string(),
            session_id: "s".to_string(),
            parent_tool_use_id: None,
            task_id: None,
            script: None,
            result_json: None,
            timestamp: None,
            agent_count: 0,
            duration_ms: None,
            total_tokens: None,
            status: Some("complete".to_string()),
            workflow_name: Some("audit".to_string()),
            agents: Vec::new(),
        }],
        workflow_agents: vec![
            WorkflowAgentRow {
                agent_id: "ag-1".to_string(),
                run_id: "wf-1".to_string(),
                session_id: "s".to_string(),
                agent_type: None,
                description: None,
                phase: Some("init".to_string()),
                label: Some("Agent 1".to_string()),
                model: None,
                state: Some("running".to_string()),
                duration_ms: None,
                tokens: None,
                tool_calls: None,
            },
            WorkflowAgentRow {
                agent_id: "ag-1".to_string(),
                run_id: "wf-1".to_string(),
                session_id: "s".to_string(),
                agent_type: None,
                description: None,
                phase: None,
                label: None,
                model: None,
                state: Some("complete".to_string()),
                duration_ms: Some(450),
                tokens: Some(300),
                tool_calls: None,
            },
        ],
        summaries: vec![SummaryRow {
            id: "sum-future".to_string(),
            session_id: "s".to_string(),
            timestamp: None,
            source: None,
            content: Some("future".to_string()),
            visibility: Some("future-state".to_string()),
            input_tokens: None,
            output_tokens: None,
        }],
    });

    assert_eq!(synthetic.messages.len(), 2);
    assert!(!synthetic.messages[0].is_meta);
    assert_eq!(synthetic.messages[1].uuid, "m-ans");
    assert_eq!(synthetic.messages[1].tool_calls.len(), 1);
    assert!(synthetic.summaries.is_empty());
    assert_eq!(synthetic.workflows[0].agent_count, 1);
    assert_eq!(
        synthetic.workflows[0].agents[0].state.as_deref(),
        Some("complete")
    );
    assert_eq!(
        synthetic.workflows[0].agents[0].phase.as_deref(),
        Some("init")
    );
}

#[test]
fn assemble_rs_contains_zero_provider_branching_identifiers() {
    let assemble_src = include_str!("../src/assemble.rs");
    let lowered = assemble_src.to_ascii_lowercase();
    for forbidden in ["claude", "codex", "kimi", "pi"] {
        assert!(
            !lowered.contains(forbidden),
            "src/assemble.rs must contain zero occurrences of `{forbidden}` (ADR-0007)"
        );
    }
}

#[test]
fn memories_support_both_stock_11_column_schema_and_sync_ready_inline_body_with_tombstones() {
    // 1. Stock 11-column `memories` schema (`packages/core/src/schema.sql`).
    let tmp_stock = TempDirGuard::new("mem-stock");
    let stock_seeded = seed_fixture_db(tmp_stock.path(), FixtureSchemaMode::StockCoreSchema)
        .expect("seed stock fixture");
    let stock_store = ObeliskStore::open_path(&stock_seeded.db_path, StoreOpenConfig::default())
        .expect("open stock store");

    let stock_caps = stock_store.memory_schema_caps();
    assert!(stock_caps.has_memories_table);
    assert!(stock_caps.has_memories_fts);
    assert!(!stock_caps.has_body_col);
    assert!(!stock_caps.has_updated_at_col);

    let active_stock = stock_store
        .list_memories(MemoryScope::Active, None)
        .expect("list stock active memories");
    assert_eq!(active_stock.len(), 1);
    assert_eq!(active_stock[0].id, "mem-stock-001");
    assert_eq!(active_stock[0].anchors.len(), 1);
    assert_eq!(active_stock[0].anchors[0].line, Some(658));
    match resolve_memory_body(&active_stock[0]) {
        ResolvedMemoryBody::FromFile { markdown, .. } => {
            assert!(markdown.contains("# Canonical Transcript Seam"));
        }
        other => panic!("expected FromFile body for stock memory, got {other:?}"),
    }

    let archived_stock = stock_store
        .list_memories(MemoryScope::Archived, None)
        .expect("list stock archived memories");
    assert_eq!(archived_stock.len(), 1);
    assert_eq!(archived_stock[0].id, "mem-stock-archived-002");
    assert!(archived_stock[0].is_deleted());

    // 2. Sync-Ready Extended 13-column `memories` schema (`body` + `updated_at`).
    let tmp_sync = TempDirGuard::new("mem-sync");
    let sync_seeded = seed_fixture_db(tmp_sync.path(), FixtureSchemaMode::SyncReadyExtended)
        .expect("seed sync fixture");
    let sync_store = ObeliskStore::open_path(&sync_seeded.db_path, StoreOpenConfig::default())
        .expect("open sync store");

    let sync_caps = sync_store.memory_schema_caps();
    assert!(sync_caps.has_memories_table);
    assert!(sync_caps.has_body_col);
    assert!(sync_caps.has_updated_at_col);

    let active_sync = sync_store
        .list_memories(MemoryScope::Active, None)
        .expect("list sync active memories");
    assert_eq!(active_sync.len(), 2);
    assert_eq!(active_sync[0].id, "mem-sync-inline-001");
    assert_eq!(active_sync[1].id, "mem-sync-fallback-002");
    assert_eq!(
        active_sync[0].effective_updated_at(),
        Some("2026-11-26T12:30:00.000Z")
    );

    // Inline `body` wins even when `path` points to a non-existent remote Mac path!
    assert!(!Path::new(active_sync[0].path.as_deref().unwrap()).exists());
    match resolve_memory_body(&active_sync[0]) {
        ResolvedMemoryBody::Inline(md) => {
            assert!(md.contains("# Read-Only WAL mmap Tuning"));
        }
        other => panic!("expected Inline body for synced memory, got {other:?}"),
    }

    // Legacy `body = NULL` row in extended DB falls back to local file on disk.
    match resolve_memory_body(&active_sync[1]) {
        ResolvedMemoryBody::FromFile { markdown, .. } => {
            assert!(markdown.contains("# FTS5 Safe Quoting Fallback"));
        }
        other => panic!("expected FromFile fallback, got {other:?}"),
    }

    // Tombstoned memory appears only under Archived / All.
    let archived_sync = sync_store
        .list_memories(MemoryScope::Archived, None)
        .expect("list sync archived memories");
    assert_eq!(archived_sync.len(), 1);
    assert_eq!(archived_sync[0].id, "mem-sync-tombstone-003");
    assert_eq!(
        archived_sync[0].deleted_reason.as_deref(),
        Some("Revoked via attune forget()")
    );

    let all_sync = sync_store
        .list_memories(MemoryScope::All, None)
        .expect("list all memories");
    assert_eq!(all_sync.len(), 3);

    // Search across inline `body` text (not indexed in stock `memories_fts`!).
    let body_hits = sync_store
        .list_memories(MemoryScope::Active, Some("sqlite3_db_release_memory"))
        .expect("search memories by inline body");
    assert_eq!(body_hits.len(), 1);
    assert_eq!(body_hits[0].id, "mem-sync-inline-001");

    // `get_memory` single lookup + calm `MissingFile` when `body` is absent and `path` is missing.
    let mut broken = sync_store
        .get_memory("mem-sync-fallback-002")
        .expect("get_memory")
        .expect("memory exists");
    broken.path = Some("/nonexistent/remote/missing-memory.md".to_string());
    match resolve_memory_body(&broken) {
        ResolvedMemoryBody::MissingFile { .. } => {
            assert_eq!(
                resolve_memory_body(&broken).markdown_or_placeholder(),
                "File not found or empty."
            );
        }
        other => panic!("expected MissingFile for missing local path, got {other:?}"),
    }
}

#[test]
fn settings_manage_spotlight_marker_inspect_index_health_and_run_build_commands() {
    let tmp = TempDirGuard::new("settings");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");
    assert_eq!(seeded.db_path, paths.db_path);
    let mut store =
        ObeliskStore::open_with_paths(paths.clone(), StoreOpenConfig::default()).expect("open");

    // 1. Spotlight `.metadata_never_index` check + idempotent creation without touching SQLite DB.
    assert!(!check_spotlight_marker(&paths));
    let created_marker = ensure_spotlight_marker(&paths).expect("create .metadata_never_index");
    assert_eq!(created_marker, paths.spotlight_marker_path);
    assert!(check_spotlight_marker(&paths));
    ensure_spotlight_marker(&paths).expect("idempotent second call");
    assert!(
        !store
            .has_external_changes()
            .expect("marker creation must not touch SQLite DB")
    );

    // 2. Read-only `index_state` health inspection (and verify viewer NEVER writes `__app_heartbeat__`).
    let health = store
        .load_index_health(1_764_151_510_000.0)
        .expect("load index health");
    assert!(health.db_exists);
    assert!(health.db_size_bytes > 0);
    assert!(health.spotlight_excluded);
    assert_eq!(health.tracked_unit_count, 2);
    assert_eq!(health.last_build_ms, Some(1_764_151_500_000.0));
    assert_eq!(
        health.app_last_successful_build_ms,
        Some(1_764_151_500_000.0)
    );
    assert_eq!(health.app_heartbeat_ms, None);
    assert!(!health.daemon_active);

    // Simulate a fresh (< 60_000 ms) vs stale (>= 60_000 ms) daemon heartbeat written externally.
    {
        let writer = Connection::open(&paths.db_path).expect("open writer");
        writer
            .execute(
                "INSERT INTO index_state (jsonl_path, mtime, lines_processed, replay_required, cursor)
                 VALUES ('__app_heartbeat__', 1764151520000.0, 0, 0, NULL)",
                [],
            )
            .expect("insert heartbeat");
    }
    let fresh_health = load_index_health_for_paths(&paths, None, 1_764_151_550_000.0);
    assert!(fresh_health.daemon_active);
    let stale_health = load_index_health_for_paths(&paths, Some(&store), 1_764_151_580_000.0);
    assert!(!stale_health.daemon_active);
    let _ = store.has_external_changes();

    // 3. `FakeBuildRunner` mutates WAL DB and triggers `WalChangeStamp` live detection.
    let fake_runner = FakeBuildRunner::succeeding(|run_paths| {
        let writer = Connection::open(&run_paths.db_path).expect("open DB in FakeBuildRunner");
        writer
            .execute(
                "INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
                 VALUES ('rebuilt-session-001', 'Indexed via FakeBuildRunner', '-Users-dev-obelisk', '/Users/dev/obelisk',
                         '2026-11-28T09:00:00.000Z', '2026-11-28T09:01:00.000Z', 'claude', 2)",
                [],
            )
            .expect("insert rebuilt session");
    });
    let out = fake_runner.run_build(&paths).expect("run fake build");
    assert!(out.ok);
    assert_eq!(fake_runner.call_count(), 1);
    assert!(
        store
            .has_external_changes()
            .expect("detect post-build WAL change")
    );
    let post_build_cat = store
        .load_catalogue(&CatalogueQuery::default())
        .expect("reload after build");
    assert_eq!(post_build_cat.sessions[0].id, "rebuilt-session-001");

    let failing_runner = FakeBuildRunner::failing("obelisk CLI not found on PATH");
    assert_eq!(
        failing_runner.run_build(&paths).unwrap_err(),
        "obelisk CLI not found on PATH"
    );

    // 4. `ProcessBuildRunner` spawns `cli_override` directly with `--build`, forwards env, and parses JSON.
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;

        let ok_script = tmp.path().join("fake-obelisk-ok.sh");
        fs::write(
            &ok_script,
            "#!/bin/sh\nif [ \"$1\" != \"--build\" ]; then exit 2; fi\nprintf '{\"ok\":true,\"db\":\"%s/obelisk.sqlite\"}\\n' \"$OBELISK_HOME\"\n",
        )
        .expect("write ok script");
        fs::set_permissions(&ok_script, fs::Permissions::from_mode(0o755))
            .expect("chmod +x ok script");

        let custom_paths = ObeliskPaths::from_explicit_db_path(&paths.db_path);
        let proc_ok = ProcessBuildRunner::new(Some(ok_script));
        let ok_res = proc_ok
            .run_build(&custom_paths)
            .expect("run ProcessBuildRunner ok");
        assert!(ok_res.ok);
        assert_eq!(ok_res.exit_code, Some(0));
        assert_eq!(
            ok_res.db_path.as_deref(),
            Some(paths.db_path.to_str().unwrap())
        );

        let err_script = tmp.path().join("fake-obelisk-err.sh");
        fs::write(
            &err_script,
            "#!/bin/sh\nprintf '{\"error\":\"Index rebuild was not published: daemon_active\"}\\n'\nexit 1\n",
        )
        .expect("write err script");
        fs::set_permissions(&err_script, fs::Permissions::from_mode(0o755))
            .expect("chmod +x err script");

        let proc_err = ProcessBuildRunner::new(Some(err_script));
        let err_res = proc_err
            .run_build(&custom_paths)
            .expect("run ProcessBuildRunner non-zero JSON error");
        assert!(!err_res.ok);
        assert_eq!(err_res.exit_code, Some(1));
        assert_eq!(
            err_res.summary_message,
            "Index rebuild was not published: daemon_active"
        );
    }
}
