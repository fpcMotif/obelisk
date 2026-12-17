// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Integration tests for `obelisk-store` covering path resolution (`OBELISK_HOME`,
//! `OBELISK_USE_XDG=1`), read-only WAL SQLite pragma contracts, `messages_fts`
//! catalogue search, ADR-0007 provider-independent session-detail assembly,
//! tool diffs, subagents, sync-ready durable memories, Spotlight
//! `.metadata_never_index`, `obelisk --build` invocation, and live WAL watching.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use obelisk_store::{
    CatalogueQuery, MemoriesQuery,
    catalogue::{query_bootstrap, query_catalogue, query_projects, query_sources, query_stats},
    db::{StoreDb, read_pragmas},
    fixture::{append_live_turn, seed_fixture_at, write_mock_obelisk_cli},
    memories::{query_memories, query_memory_by_id},
    paths::resolve_obelisk_paths_with,
    session_detail::{
        query_full_tool_call, query_message_full_text, query_session_detail, query_subagent_detail,
    },
    settings::{read_settings_snapshot, run_obelisk_build, set_metadata_never_index},
    watcher::start_live_watcher,
};
use rusqlite::Connection;
use tempfile::TempDir;

fn make_seeded_store() -> (TempDir, PathBuf, StoreDb) {
    let temp = TempDir::new().expect("create temp dir");
    let db_path = seed_fixture_at(temp.path()).expect("seed WAL fixture db");
    let store_db = StoreDb::new(db_path.clone());
    (temp, db_path, store_db)
}

#[test]
fn respects_obelisk_home_precedence_tilde_expansion_and_xdg_split_layout() {
    let home = Path::new("/home/probe");

    // 1. OBELISK_HOME has highest precedence and expands leading tilde.
    let env_custom: HashMap<&str, &str> = HashMap::from([
        ("OBELISK_HOME", "~/portable/obelisk"),
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);
    let custom = resolve_obelisk_paths_with(
        home,
        |k| env_custom.get(k).map(|v| (*v).to_string()),
        |p| p == Path::new("/home/probe/.obelisk") || p == Path::new("/home/probe/.claude/obelisk.sqlite"),
    )
    .expect("resolve custom OBELISK_HOME");
    assert_eq!(custom.layout, "custom");
    assert_eq!(custom.config_dir, "/home/probe/portable/obelisk");
    assert_eq!(custom.data_dir, "/home/probe/portable/obelisk");
    assert_eq!(
        custom.db_path,
        "/home/probe/portable/obelisk/obelisk.sqlite"
    );
    assert_eq!(
        custom.metadata_never_index_path,
        "/home/probe/portable/obelisk/.metadata_never_index"
    );
    assert!(
        custom
            .legacy_warning
            .as_deref()
            .unwrap_or("")
            .contains("advanced-configuration"),
        "expected legacy DB warning when non-legacy layout ignores ~/.claude/obelisk.sqlite"
    );

    // 2. Relative OBELISK_HOME is rejected explicitly.
    let err = resolve_obelisk_paths_with(
        home,
        |k| (k == "OBELISK_HOME").then(|| "portable/obelisk".to_string()),
        |_| false,
    )
    .expect_err("relative OBELISK_HOME must fail");
    assert!(err.contains("OBELISK_HOME must be an absolute path or begin with ~"));

    // 3. Existing ~/.obelisk legacy directory wins over opt-in OBELISK_USE_XDG=1.
    let env_xdg: HashMap<&str, &str> = HashMap::from([
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "/xdg/config"),
        ("XDG_DATA_HOME", "/xdg/data"),
    ]);
    let legacy_wins = resolve_obelisk_paths_with(
        home,
        |k| env_xdg.get(k).map(|v| (*v).to_string()),
        |p| p == Path::new("/home/probe/.obelisk"),
    )
    .expect("existing legacy dir wins");
    assert_eq!(legacy_wins.layout, "legacy");
    assert_eq!(legacy_wins.data_dir, "/home/probe/.obelisk");

    // 4. OBELISK_USE_XDG=1 splits config and data when legacy dir does not exist.
    let xdg = resolve_obelisk_paths_with(
        home,
        |k| env_xdg.get(k).map(|v| (*v).to_string()),
        |_| false,
    )
    .expect("xdg layout");
    assert_eq!(xdg.layout, "xdg");
    assert_eq!(xdg.config_dir, "/xdg/config/obelisk");
    assert_eq!(xdg.data_dir, "/xdg/data/obelisk");
    assert_eq!(xdg.settings_path, "/xdg/config/obelisk/settings.json");
    assert_eq!(xdg.db_path, "/xdg/data/obelisk/obelisk.sqlite");

    // 5. Missing or relative XDG vars fall back to ~/.config/obelisk and ~/.local/share/obelisk.
    let env_rel_xdg: HashMap<&str, &str> = HashMap::from([
        ("OBELISK_USE_XDG", "1"),
        ("XDG_CONFIG_HOME", "relative/config"),
        ("XDG_DATA_HOME", ""),
    ]);
    let fallback_xdg = resolve_obelisk_paths_with(
        home,
        |k| env_rel_xdg.get(k).map(|v| (*v).to_string()),
        |_| false,
    )
    .expect("fallback xdg");
    assert_eq!(fallback_xdg.config_dir, "/home/probe/.config/obelisk");
    assert_eq!(fallback_xdg.data_dir, "/home/probe/.local/share/obelisk");

    // 6. OBELISK_USE_XDG="true" (not "1") stays legacy.
    let non_one = resolve_obelisk_paths_with(
        home,
        |k| (k == "OBELISK_USE_XDG").then(|| "true".to_string()),
        |_| false,
    )
    .expect("non-1 stays legacy");
    assert_eq!(non_one.layout, "legacy");

    // 7. Trailing whitespace in actual directory names is preserved.
    let ws = resolve_obelisk_paths_with(
        home,
        |k| (k == "OBELISK_HOME").then(|| "/portable/obelisk ".to_string()),
        |_| false,
    )
    .expect("preserve directory whitespace");
    assert_eq!(ws.data_dir, "/portable/obelisk ");
}

#[test]
fn opens_seeded_wal_database_strictly_read_only_with_tuned_pragmas() {
    // Missing DB must never be created by the read-only viewer.
    let empty_dir = TempDir::new().expect("empty temp dir");
    let missing_db_path = empty_dir.path().join("obelisk.sqlite");
    let mut missing_store = StoreDb::new(missing_db_path.clone());
    assert!(missing_store.connection().expect("missing connection ok").is_none());
    assert!(
        !missing_db_path.exists(),
        "read-only viewer must never create an uninitialized obelisk.sqlite"
    );

    let (_temp, _db_path, mut store_db) = make_seeded_store();
    let conn = store_db
        .connection()
        .expect("open connection")
        .expect("seeded db exists");
    let pragmas = read_pragmas(conn).expect("read pragmas");

    assert_eq!(pragmas.journal_mode.to_lowercase(), "wal");
    assert!(pragmas.query_only, "query_only pragma must be enabled");
    assert_eq!(pragmas.busy_timeout_ms, 250);
    assert_eq!(pragmas.cache_size_kib, -16000);
    assert_eq!(pragmas.temp_store, 2, "temp_store must be MEMORY (2)");
    assert!(pragmas.mmap_size_bytes > 0, "mmap_size must be positive");

    let write_attempt = conn.execute(
        "INSERT INTO sessions (id, title) VALUES ('illegal-write', 'must fail')",
        [],
    );
    assert!(
        write_attempt.is_err(),
        "read-only WAL connection must reject writes"
    );
}

#[test]
fn sessions_catalogue_supports_messages_fts_search_punctuation_fallback_and_source_project_filters() {
    let (temp, _db_path, mut store_db) = make_seeded_store();
    let paths = resolve_obelisk_paths_with(
        temp.path(),
        |k| (k == "OBELISK_HOME").then(|| temp.path().to_string_lossy().into_owned()),
        |p| p.exists(),
    )
    .expect("resolve temp paths");

    let bootstrap = query_bootstrap(&paths, &mut store_db).expect("bootstrap");
    assert!(bootstrap.db_exists);
    assert_eq!(bootstrap.stats.sessions, 4);
    assert_eq!(bootstrap.stats.titled_sessions, 3);
    assert_eq!(bootstrap.stats.quiet_sessions, 1);
    assert_eq!(bootstrap.initial_catalogue.total, 3);
    assert_eq!(bootstrap.initial_catalogue.quiet_total, 1);

    let conn = store_db.connection().unwrap().unwrap();
    let sources = query_sources(conn).expect("sources");
    assert!(sources.iter().any(|s| s.id == "claude"));
    assert!(sources.iter().any(|s| s.id == "codex"));
    assert!(sources.iter().any(|s| s.id == "pi"));

    let obelisk_projects = query_projects(conn, Some("claude")).expect("claude projects");
    assert!(obelisk_projects.iter().any(|p| p.project == "obelisk"));

    // Include quiet sessions when requested.
    let with_quiet = query_catalogue(
        conn,
        &CatalogueQuery {
            include_quiet: Some(true),
            ..Default::default()
        },
    )
    .expect("catalogue with quiet");
    assert_eq!(with_quiet.total, 4);

    // Filter by source and project.
    let codex_only = query_catalogue(
        conn,
        &CatalogueQuery {
            source: Some("codex".to_string()),
            project: Some("obelisk".to_string()),
            ..Default::default()
        },
    )
    .expect("codex filter");
    assert_eq!(codex_only.total, 1);
    assert_eq!(codex_only.rows[0].source, "codex");

    // FTS5 search on message body with hyphen/operator syntax that triggers safe token fallback if needed.
    let fts_wal = query_catalogue(
        conn,
        &CatalogueQuery {
            query: Some("cache_size = -16000".to_string()),
            ..Default::default()
        },
    )
    .expect("fts search with operators/punctuation");
    assert!(fts_wal.used_fts);
    assert!(fts_wal.total >= 1);
    assert_eq!(fts_wal.rows[0].id, "claude:/workspace/obelisk:sess-001");
    assert!(fts_wal.rows[0].match_snippet.is_some());
    assert!(fts_wal.rows[0].match_count >= 1);

    // Malformed FTS5 quotes must never error.
    let malformed = query_catalogue(
        conn,
        &CatalogueQuery {
            query: Some("\"unclosed-quote Spotlight".to_string()),
            ..Default::default()
        },
    )
    .expect("malformed quote search must fall back cleanly");
    assert!(malformed.used_fts);
    assert!(
        malformed
            .rows
            .iter()
            .any(|r| r.id == "pi:/workspace/dotfiles:sess-003")
    );
}

#[test]
fn session_detail_assembles_canonical_timeline_with_zero_provider_branching_per_adr_0007() {
    let (_temp, _db_path, mut store_db) = make_seeded_store();
    let conn = store_db.connection().unwrap().unwrap();

    // 1. Inspect Claude session detail: thinking merge, tool calls in insertion order, Edit diff,
    //    standalone Skill + skill_md, Subagent attachment, Workflow attachment, visible meta,
    //    and complete exclusion of inactive/hidden messages and inactive summaries.
    let claude_detail =
        query_session_detail(conn, "claude:/workspace/obelisk:sess-001").expect("claude detail");
    assert!(claude_detail.session.is_some());
    assert_eq!(
        claude_detail.summaries.len(),
        1,
        "only visible summaries may appear in session detail"
    );

    // Ensure no inactive or hidden text leaked into timeline messages.
    for msg in &claude_detail.messages {
        let body = msg.text.as_deref().unwrap_or("");
        assert!(!body.contains("INACTIVE_SUPERSEDED_SECRET"));
        assert!(!body.contains("HIDDEN_TRANSPORT_ENVELOPE"));
    }

    // Verify Edit tool call extracted structured old_value/new_value diff.
    let has_edit_diff = claude_detail
        .messages
        .iter()
        .flat_map(|m| m.tool_calls.iter())
        .any(|tc| {
            tc.name == "Edit"
                && tc
                    .diff
                    .as_ref()
                    .is_some_and(|d| d.old_value.is_some() && d.new_value.is_some() && d.added_lines >= 1)
        });
    assert!(has_edit_diff, "Edit tool call must expose structured diff payload");

    // Verify standalone Skill call kept its skill_md without merging neighboring tool_use turns.
    let skill_turn = claude_detail
        .messages
        .iter()
        .find(|m| m.skill_md.is_some())
        .expect("standalone skill turn with skill_md");
    assert_eq!(skill_turn.tool_calls.len(), 1);
    assert_eq!(skill_turn.tool_calls[0].presentation, "skill");

    // Verify Subagent attachment and Subagent conversation timeline loading.
    let subagent_call = claude_detail
        .messages
        .iter()
        .flat_map(|m| m.tool_calls.iter())
        .find(|tc| tc.subagent.is_some())
        .expect("tool call with attached subagent");
    let sub_badge = subagent_call.subagent.as_ref().unwrap();
    assert_eq!(sub_badge.agent_id, "agent-audit-1");

    let sub_detail = query_subagent_detail(
        conn,
        "claude:/workspace/obelisk:sess-001",
        "agent-audit-1",
    )
    .expect("subagent timeline");
    assert!(!sub_detail.messages.is_empty());
    assert!(
        sub_detail
            .messages
            .iter()
            .any(|m| !m.tool_calls.is_empty()),
        "subagent timeline must assemble its own tool calls and results"
    );

    // Verify Workflow attachment.
    let has_workflow = claude_detail
        .messages
        .iter()
        .flat_map(|m| m.tool_calls.iter())
        .any(|tc| {
            tc.workflow
                .as_ref()
                .is_some_and(|wf| wf.run_id == "wf-run-1" && wf.agents.len() == 2)
        });
    assert!(has_workflow, "Workflow tool call must attach workflow agents");

    // 2. Inspect Codex session detail: `:think` parent-linked reasoning + `apply_patch` unified diff + error badge.
    let codex_detail =
        query_session_detail(conn, "codex:/workspace/obelisk:sess-002").expect("codex detail");
    let codex_assistant = codex_detail
        .messages
        .iter()
        .find(|m| m.uuid == "codex-ans-1")
        .expect("codex assistant turn");
    assert!(
        codex_assistant.thinking.is_some(),
        ":think child record must attach to parent assistant message regardless of provider"
    );
    let has_patch_diff = codex_detail
        .messages
        .iter()
        .flat_map(|m| m.tool_calls.iter())
        .any(|tc| tc.diff.as_ref().is_some_and(|d| d.patch.is_some()));
    assert!(has_patch_diff, "apply_patch tool call must produce unified patch diff");
    let has_error_tool = codex_detail
        .messages
        .iter()
        .flat_map(|m| m.tool_calls.iter())
        .any(|tc| tc.is_error);
    assert!(has_error_tool, "failed tool result must mark is_error = true");

    // 3. On-demand full message text and full tool call payload queries.
    let first_visible_uuid = &claude_detail.messages[0].uuid;
    assert!(
        query_message_full_text(conn, first_visible_uuid)
            .expect("full text query")
            .is_some()
    );
    assert!(
        query_full_tool_call(conn, "claude:/workspace/obelisk:sess-001", &subagent_call.id)
            .expect("full tool call")
            .is_some()
    );
}

#[test]
fn memories_expose_sync_ready_fields_id_body_updated_at_deleted_at_across_stock_and_extended_schemas() {
    let (temp, db_path, mut store_db) = make_seeded_store();

    // 1. Stock Stage 1 schema (no inline body/updated_at columns in SQLite yet).
    {
        let conn = store_db.connection().unwrap().unwrap();
        let active = query_memories(conn, &MemoriesQuery::default()).expect("active memories");
        assert_eq!(active.len(), 2, "default memories query omits deleted_at tombstones");

        let mem1 = query_memory_by_id(conn, "mem-001")
            .expect("query mem-001")
            .expect("mem-001 exists");
        assert_eq!(mem1.id, "mem-001");
        assert_eq!(mem1.body_source, "file");
        assert!(mem1.body.contains("busy_timeout = 250"));
        assert!(!mem1.updated_at.is_empty());
        assert!(mem1.deleted_at.is_none());
        assert_eq!(mem1.content_hash.len(), 64, "SHA-256 hex digest");
        assert_eq!(
            mem1.session_title.as_deref(),
            Some("Optimize SQLite WAL reader and FTS5 search")
        );

        // Missing local path falls back cleanly to summary so synced/moved machines never fail.
        let mem2 = query_memory_by_id(conn, "mem-002")
            .expect("query mem-002")
            .expect("mem-002 exists");
        assert_eq!(mem2.body_source, "summary-fallback");
        assert_eq!(mem2.body, mem2.summary);

        // Archived tombstone query.
        let archived = query_memories(
            conn,
            &MemoriesQuery {
                only_deleted: Some(true),
                ..Default::default()
            },
        )
        .expect("archived memories");
        assert_eq!(archived.len(), 1);
        assert_eq!(archived[0].id, "mem-003");
        assert!(archived[0].deleted_at.is_some());
    }

    // 2. Extended Stage 1/3 schema with inline `body` and `updated_at` columns added by a writer.
    store_db.invalidate();
    {
        let writer = Connection::open(&db_path).expect("open writer for schema extension test");
        writer
            .execute_batch(
                "ALTER TABLE memories ADD COLUMN body TEXT;
                 ALTER TABLE memories ADD COLUMN updated_at TEXT;
                 INSERT INTO memories (id, project, path, summary, body, created_at, updated_at, deleted_at)
                 VALUES (
                   'mem-sync-inline',
                   'obelisk',
                   '/remote-mac/Users/alice/note.md',
                   'Synced Convex durable conclusion',
                   '# Cross-Machine Synced Memory\n\nBody carried inline without local path dependency.',
                   '2026-12-17T01:00:00.000Z',
                   '2026-12-17T03:45:00.000Z',
                   NULL
                 );",
            )
            .expect("insert inline sync-ready memory");
    }

    let conn = store_db.connection().unwrap().unwrap();
    let synced = query_memory_by_id(conn, "mem-sync-inline")
        .expect("query synced memory")
        .expect("synced memory exists");
    assert_eq!(synced.id, "mem-sync-inline");
    assert_eq!(synced.body_source, "inline");
    assert!(synced.body.contains("Cross-Machine Synced Memory"));
    assert_eq!(synced.updated_at, "2026-12-17T03:45:00.000Z");
    assert!(synced.deleted_at.is_none());
    let _ = temp;
}

#[test]
fn settings_manage_metadata_never_index_and_trigger_obelisk_build() {
    let (temp, _db_path, mut store_db) = make_seeded_store();
    let home_str = temp.path().to_string_lossy().into_owned();
    let paths = resolve_obelisk_paths_with(
        temp.path(),
        |k| (k == "OBELISK_HOME").then(|| home_str.clone()),
        |p| p.exists(),
    )
    .expect("resolve paths");

    let snap_before = read_settings_snapshot(&paths, &mut store_db, None).expect("settings before");
    assert!(snap_before.db_exists);
    assert!(snap_before.db_size_bytes > 0);
    assert!(!snap_before.metadata_never_index);
    assert_eq!(snap_before.stats.sessions, 4);

    // Enable .metadata_never_index Spotlight exclusion marker.
    let enabled = set_metadata_never_index(&paths, true).expect("enable .metadata_never_index");
    assert!(enabled);
    assert!(Path::new(&paths.metadata_never_index_path).exists());

    let snap_after = read_settings_snapshot(&paths, &mut store_db, None).expect("settings after");
    assert!(snap_after.metadata_never_index);

    // Disable .metadata_never_index and re-enable to prove idempotent convergence.
    assert!(!set_metadata_never_index(&paths, false).expect("disable .metadata_never_index"));
    assert!(set_metadata_never_index(&paths, true).expect("re-enable .metadata_never_index"));

    // Run `obelisk --build` using the deterministic mock CLI executable.
    let mock_cli = write_mock_obelisk_cli(temp.path()).expect("write mock obelisk cli");
    // Pass mock_cli via repo_cli_fallback or OBELISK_CLI: let's test via OBELISK_CLI in a scoped way
    // or pass Path::new(&mock_cli) directly if supported. Setting OBELISK_CLI safely in this test:
    // SAFETY: test runs in this single integration test binary and restores OBELISK_CLI immediately.
    unsafe {
        std::env::set_var("OBELISK_CLI", &mock_cli);
    }
    let build_res = run_obelisk_build(&paths, Some(&home_str), None);
    unsafe {
        std::env::remove_var("OBELISK_CLI");
    }
    assert!(build_res.ok, "build failed: {:?}", build_res);
    assert_eq!(build_res.exit_code, 0);
    assert_eq!(build_res.sessions_indexed, Some(4));
}

#[tokio::test]
async fn live_watcher_emits_coalesced_events_on_wal_writes_and_stops_cleanly() {
    let (temp, _db_path, mut store_db) = make_seeded_store();
    let home_str = temp.path().to_string_lossy().into_owned();
    let paths = resolve_obelisk_paths_with(
        temp.path(),
        |k| (k == "OBELISK_HOME").then(|| home_str.clone()),
        |p| p.exists(),
    )
    .expect("resolve paths");

    let (handle, mut rx) = start_live_watcher(&paths).expect("start live watcher");
    // Give the OS watcher a brief moment to register its kernel descriptor before mutating.
    tokio::time::sleep(Duration::from_millis(80)).await;

    append_live_turn(
        temp.path(),
        "claude:/workspace/obelisk:sess-001",
        "live-msg-999",
        "Live WAL watcher picked up new evidence without polling.",
    )
    .expect("append live WAL turn");

    let event = tokio::time::timeout(Duration::from_secs(4), rx.recv())
        .await
        .expect("timed out waiting for live WAL watch event")
        .expect("watcher channel unexpectedly closed");
    assert!(event.revision >= 1);
    assert!(event.db_exists);

    store_db.refresh_if_needed();
    let conn = store_db.connection().unwrap().unwrap();
    let stats = query_stats(conn).expect("updated stats");
    assert!(stats.messages >= 1);
    let detail =
        query_session_detail(conn, "claude:/workspace/obelisk:sess-001").expect("updated detail");
    assert!(
        detail
            .messages
            .iter()
            .any(|m| m.uuid == "live-msg-999" || m.text.as_deref().unwrap_or("").contains("Live WAL watcher")),
        "new WAL message must be immediately readable after watcher notification"
    );

    handle.stop();
}
