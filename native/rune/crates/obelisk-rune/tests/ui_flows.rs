// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use obelisk_rune::{
    ActiveTab, ObeliskApp, build_app_for_test, build_app_with_paths,
    store::{
        FakeBuildRunner, FixtureSchemaMode, ObeliskPaths, ProcessBuildRunner, seed_fixture_db,
    },
};
use rune::{Env, Key, KeyEvent, Runtime};

struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn new(label: &str) -> Self {
        static SEQ: AtomicU64 = AtomicU64::new(1);
        let base = std::env::temp_dir();
        let pid = std::process::id();
        let n = SEQ.fetch_add(1, Ordering::Relaxed);
        let candidate = base.join(format!("obelisk-rune-ui-test-{label}-{pid}-{n}"));
        fs::create_dir_all(&candidate).expect("create temp test dir");
        let real = fs::canonicalize(&candidate).unwrap_or(candidate);
        Self { path: real }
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

fn visible_texts<S: 'static>(rt: &Runtime<S>) -> Vec<String> {
    rt.elements()
        .into_iter()
        .filter(|e| !e.exiting)
        .flat_map(|e| [e.text, e.label, e.accessible_name])
        .flatten()
        .collect()
}

fn has_visible_substr<S: 'static>(rt: &Runtime<S>, needle: &str) -> bool {
    visible_texts(rt).iter().any(|t| t.contains(needle))
}

fn assert_no_overflows<S: 'static>(rt: &Runtime<S>, context: &str) {
    let warnings = rt.overflow_warnings();
    assert!(
        warnings.is_empty(),
        "expected zero horizontal layout overflows in {context}, got: {warnings:#?}"
    );
}

fn wait_until_idle(rt: &mut Runtime<ObeliskApp>) {
    for _ in 0..250 {
        rt.frame(1.0 / 60.0);
        if !rt.state.has_pending_work() {
            rt.settle_all();
            rt.frame(1.0 / 60.0);
            return;
        }
        std::thread::sleep(Duration::from_millis(4));
    }
    panic!("timed out waiting for background worker / rebuild task to settle");
}

fn type_text<S: 'static>(rt: &mut Runtime<S>, input: &str) {
    for ch in input.chars() {
        rt.key(KeyEvent::from(Key::Text(ch.to_string())));
    }
    rt.frame(1.0 / 60.0);
}

fn insert_session_via_sqlite(db_path: &Path, session_id: &str, title: &str) {
    let script = r#"
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute("PRAGMA journal_mode = WAL")
conn.execute(
    """INSERT INTO sessions
       (id, title, project, project_path, started_at, ended_at, git_branch, message_count, source)
       VALUES (?, ?, '-Users-dev-obelisk', '/Users/dev/obelisk',
               '2026-11-29T11:00:00.000Z', '2026-11-29T11:02:00.000Z', 'main', 2, 'claude')""",
    (sys.argv[2], sys.argv[3]),
)
conn.execute(
    """INSERT INTO messages
       (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, source)
       VALUES (?, ?, 'user', '2026-11-29T11:00:00.000Z', 'user',
               'Verify post-build live refresh into native catalogue.', 'text', 0, 'visible', 'claude')""",
    (sys.argv[2] + "-u1", sys.argv[2]),
)
conn.commit()
conn.close()
"#;
    let status = Command::new("python3")
        .arg("-c")
        .arg(script)
        .arg(db_path)
        .arg(session_id)
        .arg(title)
        .status()
        .expect("spawn python3 sqlite3 writer for FakeBuildRunner");
    assert!(status.success(), "python3 sqlite3 insert must succeed");
}

#[test]
fn catalogue_renders_deterministic_order_quiet_toggle_and_source_project_filters() {
    let tmp = TempDirGuard::new("catalogue-flows");
    let _seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");

    let mut rt = build_app_for_test(paths, Arc::new(ProcessBuildRunner::default()))
        .headless_runtime((1280.0, 820.0), Env::new(true, 1.0));
    rt.set_wheel_glide(false);
    rt.frame(0.0);

    assert_no_overflows(&rt, "initial dark catalogue");

    // 1. All 4 non-quiet multi-provider sessions mount in deterministic tie-broken order:
    //    `d2510000-...` > `codex:019e8951-...` (tied at 2026-11-26T10:05:00.000Z) > `pi:...` > `kimi:...`
    let (_, y_claude) = rt
        .find("session-row-d2510000-0000-4000-8000-000000000001")
        .expect("claude session row mounted");
    let (_, y_codex) = rt
        .find("session-row-codex:019e8951-3e7d-7343-a3e3-05bff48a317d")
        .expect("codex session row mounted");
    let (_, y_pi) = rt
        .find("session-row-pi:7f3a9c12:tool-probe")
        .expect("pi session row mounted");
    let (_, y_kimi) = rt
        .find("session-row-kimi:session-native-1")
        .expect("kimi session row mounted");

    assert!(
        y_claude < y_codex && y_codex < y_pi && y_pi < y_kimi,
        "expected deterministic descending order, got Y positions: claude={y_claude}, codex={y_codex}, pi={y_pi}, kimi={y_kimi}"
    );
    assert!(
        rt.find("session-row-quiet-untitled-001").is_none(),
        "quiet untitled session must be hidden by default"
    );

    // 2. Toggle `"btn-toggle-quiet"` -> reveals `quiet-untitled-001`
    rt.click("btn-toggle-quiet");
    assert!(
        rt.find("session-row-quiet-untitled-001").is_some(),
        "toggling quiet sessions must reveal quiet-untitled-001"
    );
    assert!(has_visible_substr(&rt, "Untitled session"));
    rt.click("btn-toggle-quiet");
    assert!(rt.find("session-row-quiet-untitled-001").is_none());

    // 3. Filter by source pills (`codex`, `pi`, then `all`)
    rt.click("source-pill-codex");
    assert!(
        rt.find("session-row-codex:019e8951-3e7d-7343-a3e3-05bff48a317d")
            .is_some()
    );
    assert!(
        rt.find("session-row-d2510000-0000-4000-8000-000000000001")
            .is_none()
    );
    assert!(rt.find("session-row-pi:7f3a9c12:tool-probe").is_none());

    rt.click("source-pill-pi");
    assert!(rt.find("session-row-pi:7f3a9c12:tool-probe").is_some());
    assert!(
        rt.find("session-row-codex:019e8951-3e7d-7343-a3e3-05bff48a317d")
            .is_none()
    );

    rt.click("source-pill-all");
    assert_eq!(rt.state.catalogue.sessions.len(), 4);

    // 4. Filter by project dropdown (`Select` `"project-filter"` -> trigger `"project-filter-trigger"`)
    rt.click("project-filter-trigger");
    rt.click("project-filter-option--Users-dev-rune-bench");
    assert_eq!(rt.state.catalogue.sessions.len(), 1);
    assert_eq!(rt.state.catalogue.sessions[0].id, "pi:7f3a9c12:tool-probe");

    // Reset project back to `"All projects"`
    rt.click("project-filter-trigger");
    rt.click("project-filter-option-__all__");
    assert_eq!(rt.state.catalogue.sessions.len(), 4);

    // 5. Sort toggle (`"btn-toggle-sort"`) flips descending to ascending
    rt.click("btn-toggle-sort");
    let (_, y_kimi_asc) = rt
        .find("session-row-kimi:session-native-1")
        .expect("kimi mounted");
    let (_, y_claude_asc) = rt
        .find("session-row-d2510000-0000-4000-8000-000000000001")
        .expect("claude mounted");
    assert!(
        y_kimi_asc < y_claude_asc,
        "Oldest sort must place Kimi before Claude"
    );
    assert_no_overflows(&rt, "sorted catalogue");

    // 6. Keyboard shortcuts: `Down` steps selection, `Cmd+2` -> Memories, `Cmd+3` -> Settings, `Cmd+1` -> Sessions
    rt.key(KeyEvent::from(Key::Command('2')));
    rt.frame(1.0 / 60.0);
    assert_eq!(rt.state.active_tab, ActiveTab::Memories);
    rt.key(KeyEvent::from(Key::Command('3')));
    rt.frame(1.0 / 60.0);
    assert_eq!(rt.state.active_tab, ActiveTab::Settings);
    rt.key(KeyEvent::from(Key::Command('1')));
    rt.frame(1.0 / 60.0);
    assert_eq!(rt.state.active_tab, ActiveTab::Sessions);
}

#[test]
fn search_sessions_executes_fts5_handles_hyphenated_queries_and_excludes_hidden_inactive_meta() {
    let tmp = TempDirGuard::new("fts-flows");
    let _seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");

    let mut rt = build_app_for_test(paths, Arc::new(ProcessBuildRunner::default()))
        .headless_runtime((1280.0, 820.0), Env::new(true, 1.0));
    rt.frame(0.0);

    // 1. Search `SQLITE_BUSY_SNAPSHOT` -> matches Claude session + displays FTS snippet cleanly
    rt.focus_by_role("textbox", "Search sessions");
    type_text(&mut rt, "SQLITE_BUSY_SNAPSHOT");
    assert_eq!(rt.state.search_edit.text, "SQLITE_BUSY_SNAPSHOT");
    assert_eq!(rt.state.catalogue.sessions.len(), 1);
    assert_eq!(
        rt.state.catalogue.sessions[0].id,
        "d2510000-0000-4000-8000-000000000001"
    );
    assert!(!rt.state.catalogue.fts_hits.is_empty());
    assert!(rt.find("fts-hits-panel").is_some());
    let texts = visible_texts(&rt);
    assert!(
        texts.iter().any(|t| t.contains("SQLITE_BUSY_SNAPSHOT")),
        "FTS snippet must display matched term"
    );
    assert!(
        !texts.iter().any(|t| t.contains('«') || t.contains('»')),
        "raw FTS5 sentinel markers must be stripped from rendered UI text"
    );

    // Click the FTS hit -> focuses matching message UUID
    let first_hit_uuid = rt.state.catalogue.fts_hits[0].message_uuid.clone();
    rt.click(&format!("fts-hit-{first_hit_uuid}"));
    assert_eq!(
        rt.state.focused_message_uuid.as_deref(),
        Some(first_hit_uuid.as_str())
    );
    assert_no_overflows(&rt, "FTS hits panel");

    // 2. Escape clears active search
    rt.key(KeyEvent::from(Key::Escape));
    rt.frame(1.0 / 60.0);
    assert_eq!(rt.state.search_edit.text, "");
    assert_eq!(rt.state.catalogue.sessions.len(), 4);

    // 3. Hyphenated queries (`utf-8`, `rusqlite`) work cleanly without FTS5 syntax failure
    for query in ["utf-8", "rusqlite"] {
        rt.focus_by_role("textbox", "Search sessions");
        type_text(&mut rt, query);
        assert!(
            rt.state
                .catalogue
                .sessions
                .iter()
                .any(|s| s.id == "codex:019e8951-3e7d-7343-a3e3-05bff48a317d"),
            "query '{query}' must surface Codex session"
        );
        rt.key(KeyEvent::from(Key::Escape));
        rt.frame(1.0 / 60.0);
    }

    // 4. Hidden, inactive, and is_meta=1 tokens MUST be excluded from search results
    for excluded_token in [
        "hidden_secret_envelope_token",
        "superseded_branch_token_omega",
        "meta_only_reminder_token",
    ] {
        rt.focus_by_role("textbox", "Search sessions");
        type_text(&mut rt, excluded_token);
        assert!(
            rt.state.catalogue.sessions.is_empty(),
            "excluded token '{excluded_token}' must return zero sessions"
        );
        assert!(
            rt.state.catalogue.fts_hits.is_empty(),
            "excluded token '{excluded_token}' must return zero FTS hits"
        );
        rt.key(KeyEvent::from(Key::Escape));
        rt.frame(1.0 / 60.0);
    }
}

#[test]
fn timeline_renders_adr0007_items_expands_diffs_and_errors_and_drills_into_subagents() {
    let tmp = TempDirGuard::new("timeline-flows");
    let _seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");

    let mut rt = build_app_for_test(paths, Arc::new(ProcessBuildRunner::default()))
        .headless_runtime((1280.0, 820.0), Env::new(true, 1.0));
    rt.set_wheel_glide(false);
    rt.frame(0.0);

    // 1. Select Claude session -> renders user prompt, assistant turn, Skill card, Workflow card
    rt.click("session-row-d2510000-0000-4000-8000-000000000001");
    assert!(has_visible_substr(
        &rt,
        "I inspected the SQLite connection setup and updated the reader pragmas."
    ));
    assert!(has_visible_substr(&rt, "adapter-review"));
    assert!(has_visible_substr(&rt, "adapter-audit"));
    assert!(
        !has_visible_substr(&rt, "Verified messages_fts_ai"),
        "subagent sidechain messages must not leak into main session timeline"
    );

    // 2. Expand Edit tool call (`"tool-c1-call-edit-trigger"`) -> mounts unified diff `+` / `-` lines
    rt.click("tool-c1-call-edit-trigger");
    assert!(
        has_visible_substr(&rt, "+PRAGMA mmap_size=268435456")
            || has_visible_substr(&rt, "PRAGMA query_only=ON; PRAGMA mmap_size=268435456;"),
        "expanding Edit tool call must mount added diff line"
    );
    assert!(
        has_visible_substr(&rt, "+1") && has_visible_substr(&rt, "−1"),
        "diff header must render +additions / −deletions stats"
    );

    // 3. Expand Bash error tool call (`"tool-c1-call-bash-trigger"`) -> mounts `$ npm test` & `Exit code 1`
    rt.click("tool-c1-call-bash-trigger");
    assert!(has_visible_substr(&rt, "npm test"));
    assert!(
        has_visible_substr(&rt, "Exit code 1"),
        "expanding failed Bash tool call must display Exit code 1 error output"
    );
    assert_no_overflows(&rt, "expanded Claude timeline");

    // 4. Drill into Subagent transcript (`"btn-subagent-c1-subagent-reviewer"`) and return cleanly
    rt.click("btn-subagent-c1-subagent-reviewer");
    assert!(rt.find("btn-back-to-session").is_some());
    assert!(
        has_visible_substr(
            &rt,
            "Verified messages_fts_ai, messages_fts_au, and messages_fts_ad triggers."
        ),
        "subagent transcript must render via canonical ADR 0007 timeline"
    );
    assert_no_overflows(&rt, "subagent transcript timeline");

    rt.click("btn-back-to-session");
    assert!(rt.find("btn-back-to-session").is_none());
    assert!(has_visible_substr(
        &rt,
        "I inspected the SQLite connection setup and updated the reader pragmas."
    ));

    // 5. Select Codex session -> hidden envelope omitted, `:think` attached, `apply_patch` diff renders
    rt.click("session-row-codex:019e8951-3e7d-7343-a3e3-05bff48a317d");
    assert!(
        !has_visible_substr(&rt, "hidden_secret_envelope_token"),
        "hidden context envelope must never render in timeline"
    );
    assert!(rt.find("thinking-cx-a1-trigger").is_some());
    rt.click("tool-cx-call-patch-trigger");
    assert!(
        has_visible_substr(&rt, "-rusqlite = \"0.44\"")
            && has_visible_substr(&rt, "+rusqlite = { version = \"0.44\""),
        "expanding Codex apply_patch must mount unified +/- diff lines"
    );
    assert_no_overflows(&rt, "expanded Codex timeline");

    // 6. Select Pi session -> inactive branch omitted, visible compaction summary retained
    rt.click("session-row-pi:7f3a9c12:tool-probe");
    assert!(!has_visible_substr(&rt, "superseded_branch_token_omega"));
    assert!(has_visible_substr(
        &rt,
        "Reader anchor drift remained 0.0px across forward and backward virtual scroll."
    ));
    assert!(has_visible_substr(
        &rt,
        "Compacted Pi scroll benchmark setup"
    ));
}

#[test]
fn memories_render_sync_ready_inline_body_local_fallback_archived_tombstones_and_session_jump() {
    let tmp = TempDirGuard::new("memories-sync");
    let _seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");

    // Mount in Light mode (`Env::new(false, 1.0)`) to verify light palette & zero overflows too!
    let mut rt = build_app_for_test(paths, Arc::new(ProcessBuildRunner::default()))
        .headless_runtime((1280.0, 820.0), Env::new(false, 1.0));
    rt.frame(0.0);
    assert_no_overflows(&rt, "light mode catalogue");

    // 1. Switch to `Memories` tab
    rt.click_by_role("tab", "Memories");
    assert_eq!(rt.state.active_tab, ActiveTab::Memories);
    assert_no_overflows(&rt, "light mode memories");

    // Verify sync-ready `mem-sync-inline-001`: renders `id`, `updated_at`, anchor, and inline `body`
    // even though `/Users/remote-macbook/...` does not exist on this machine!
    assert!(has_visible_substr(&rt, "mem-sync-inline-001"));
    assert!(has_visible_substr(&rt, "2026-11-26T12:30:00.000Z"));
    assert!(has_visible_substr(&rt, "packages/core/src/db.ts:52"));
    assert!(
        has_visible_substr(&rt, "Read-Only WAL mmap Tuning"),
        "inline SQLite body markdown must render offline without remote file path"
    );

    // 2. Select `mem-sync-fallback-002` -> falls back cleanly to local `.md` file on disk
    rt.click("memory-row-mem-sync-fallback-002");
    assert!(has_visible_substr(&rt, "mem-sync-fallback-002"));
    assert!(has_visible_substr(&rt, "FTS5 Safe Quoting Fallback"));

    // Toggle Raw Source view (`"btn-memory-toggle-raw"`) and back
    rt.click("btn-memory-toggle-raw");
    assert!(rt.state.memory_show_raw);
    assert_no_overflows(&rt, "memory raw source view");
    rt.click("btn-memory-toggle-raw");
    assert!(!rt.state.memory_show_raw);

    // 3. Switch scope to `Archived` -> reveals tombstoned `mem-sync-tombstone-003` with `deleted_at`
    rt.click_by_role("radio", "Archived");
    assert!(rt.find("memory-row-mem-sync-tombstone-003").is_some());
    assert!(has_visible_substr(&rt, "mem-sync-tombstone-003"));
    assert!(has_visible_substr(&rt, "2026-11-26T13:00:00.000Z"));
    assert!(has_visible_substr(&rt, "Revoked via attune forget()"));
    assert_no_overflows(&rt, "archived tombstone memory");

    // 4. Click `"btn-memory-open-session"` -> jumps to Sessions tab and opens `pi:7f3a9c12:tool-probe`
    rt.click("btn-memory-open-session");
    assert_eq!(rt.state.active_tab, ActiveTab::Sessions);
    assert_eq!(
        rt.state.selected_session_id.as_deref(),
        Some("pi:7f3a9c12:tool-probe")
    );
    assert!(has_visible_substr(
        &rt,
        "Reader anchor drift remained 0.0px across forward and backward virtual scroll."
    ));

    // 5. Verify Stock 11-column schema (`FixtureSchemaMode::StockCoreSchema`) also works seamlessly!
    let tmp_stock = TempDirGuard::new("memories-stock");
    let _seeded_stock = seed_fixture_db(tmp_stock.path(), FixtureSchemaMode::StockCoreSchema)
        .expect("seed stock fixture");
    let stock_paths =
        ObeliskPaths::resolve(tmp_stock.path(), |_| None, |p| p.exists()).expect("resolve stock");
    let mut rt_stock = build_app_for_test(stock_paths, Arc::new(ProcessBuildRunner::default()))
        .headless_runtime((1280.0, 820.0), Env::new(true, 1.0));
    rt_stock.frame(0.0);
    rt_stock.click_by_role("tab", "Memories");
    assert!(has_visible_substr(&rt_stock, "mem-stock-001"));
    assert!(has_visible_substr(&rt_stock, "Canonical Transcript Seam"));
    assert_no_overflows(&rt_stock, "stock 11-column memories");
}

#[test]
fn settings_create_spotlight_marker_and_trigger_async_rebuild_reloading_new_sessions() {
    let tmp = TempDirGuard::new("settings-flows");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::resolve(tmp.path(), |_| None, |p| p.exists()).expect("resolve paths");

    let fake_runner = Arc::new(FakeBuildRunner::succeeding(|run_paths| {
        insert_session_via_sqlite(
            &run_paths.db_path,
            "rebuilt-live-session-006",
            "Live post-build indexed session",
        );
    }));

    // Exercise the real deferred `App::on_ready` + `rune::task::serve("obelisk-sqlite")` pipeline!
    let mut rt = build_app_with_paths(paths.clone(), fake_runner.clone())
        .headless_runtime_with_on_ready((1280.0, 820.0), Env::new(true, 1.0));

    // Frame 1 renders immediately before `on_ready` finishes opening SQLite
    rt.frame(0.0);
    // Drain the background `rune::task::serve` initial hydration
    wait_until_idle(&mut rt);
    assert_eq!(rt.state.catalogue.sessions.len(), 4);

    // Switch to Settings tab
    rt.click_by_role("tab", "Settings");
    wait_until_idle(&mut rt);
    assert_eq!(rt.state.active_tab, ActiveTab::Settings);
    assert!(has_visible_substr(&rt, &seeded.db_path.to_string_lossy()));
    assert!(has_visible_substr(&rt, "busy_timeout = 250"));
    assert!(has_visible_substr(&rt, "cache_size = -16000"));
    assert!(has_visible_substr(&rt, "temp_store = MEMORY"));
    assert!(has_visible_substr(&rt, "mmap_size = 256 MiB"));
    assert!(has_visible_substr(&rt, "Not configured"));
    assert_no_overflows(&rt, "settings initial");

    // 1. Click `"btn-create-spotlight-marker"` -> creates `.metadata_never_index` on disk
    assert!(!paths.spotlight_marker_path.exists());
    rt.click("btn-create-spotlight-marker");
    assert!(
        paths.spotlight_marker_path.is_file(),
        ".metadata_never_index must exist on disk after button press"
    );
    assert!(has_visible_substr(&rt, "Active"));

    // 2. Click `"btn-copy-db-path"` -> copies exact db_path to OS clipboard
    rt.click("btn-copy-db-path");
    assert_eq!(
        rt.take_copy_request().as_deref(),
        Some(paths.db_path.to_string_lossy().as_ref())
    );

    // 3. Click `"btn-rebuild-index"` -> runs FakeBuildRunner off-thread, updates build banner,
    //    and reloads the newly inserted WAL session into the catalogue!
    rt.click("btn-rebuild-index");
    wait_until_idle(&mut rt);
    assert_eq!(fake_runner.call_count(), 1);
    assert!(has_visible_substr(&rt, "Index rebuilt successfully"));
    assert_no_overflows(&rt, "settings after rebuild");

    // Switch back to Sessions tab -> new session is at the top of the catalogue!
    rt.click_by_role("tab", "Sessions");
    assert_eq!(rt.state.catalogue.sessions.len(), 5);
    assert_eq!(
        rt.state.catalogue.sessions[0].id,
        "rebuilt-live-session-006"
    );
    assert!(has_visible_substr(&rt, "Live post-build indexed session"));
    assert_no_overflows(&rt, "catalogue after live rebuild");
}

#[test]
fn timeline_sources_enforce_adr0007_zero_provider_branching() {
    let crate_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
    let timeline_view =
        fs::read_to_string(crate_dir.join("src/views/timeline.rs")).expect("read timeline.rs");
    let timeline_model = fs::read_to_string(crate_dir.join("src/timeline_model.rs"))
        .expect("read timeline_model.rs");

    let forbidden_providers = [
        "\"claude\"",
        "\"codex\"",
        "\"pi\"",
        "\"kimi\"",
        "\"opencode\"",
        "\"antigravity\"",
        "\"antigravity-cli\"",
        "\"codexhost-antigravity\"",
        "\"copilot\"",
        "\"deepseek\"",
        "\"dsbot\"",
        "\"devin\"",
        "\"hermes\"",
        "\"kiro\"",
        "\"minimax\"",
        "\"omp\"",
        "\"zcode\"",
    ];

    for (name, src) in [
        ("src/views/timeline.rs", &timeline_view),
        ("src/timeline_model.rs", &timeline_model),
    ] {
        for lit in forbidden_providers {
            assert!(
                !src.contains(lit),
                "{name} must have zero provider-specific literals or branches (found {lit})"
            );
        }
        assert!(
            !src.contains("session.source ==")
                && !src.contains("match session.source")
                && !src.contains("match &session.source")
                && !src.contains("session.source.as_str()"),
            "{name} must never branch on session.source per ADR 0007"
        );
    }
}

#[test]
fn headless_png_rasterization_and_untrusted_url_scheme_guard() {
    let tmp = TempDirGuard::new("png-and-url-guard");
    let seeded =
        seed_fixture_db(tmp.path(), FixtureSchemaMode::SyncReadyExtended).expect("seed fixture");
    let paths = ObeliskPaths::from_explicit_db_path(&seeded.db_path);
    let runner: Arc<dyn obelisk_store::BuildCommandRunner> =
        Arc::new(FakeBuildRunner::succeeding(|_| {}));

    let mut rt =
        build_app_for_test(paths, runner).headless_runtime((1280.0, 820.0), Env::new(true, 1.0));
    rt.set_wheel_glide(false);
    rt.frame(0.0);

    // 1. Verify CpuPainter renders non-blank RGBA pixels and encodes valid PNG output
    let mut painter = rune::render::cpu_boot::CpuPainter::new(2);
    let pixels = painter
        .capture_subtree(&mut rt, "obelisk-root")
        .expect("capture obelisk-root subtree pixels");
    let (width, height) = pixels.size();
    let rgba = pixels.rgba();
    assert_eq!((width, height), (1280, 820));
    let non_zero_samples = rgba
        .as_chunks::<4>()
        .0
        .iter()
        .filter(|px| px[3] > 0)
        .count();
    assert!(
        non_zero_samples > 1_000_000,
        "rendered frame must paint opaque UI pixels across the window"
    );
    let png_path = tmp.path().join("obelisk-sessions.png");
    rune::render::write_png(&png_path, width, height, &rgba).expect("write PNG snapshot");
    let png_bytes = fs::read(&png_path).expect("read written PNG");
    assert!(png_bytes.starts_with(b"\x89PNG\r\n\x1a\n"));
    assert!(png_bytes.len() > 10_000);

    // 2. Verify untrusted transcript URL schemes (`file:`, `javascript:`, custom `.app` launchers)
    //    are strictly rejected before reaching OS URL handlers (CONTRIBUTING.md #5).
    rt.update(|_, tx| {
        assert!(
            tx.open_url("file:///System/Applications/Calculator.app")
                .is_err()
        );
        assert!(tx.open_url("javascript:alert(1)").is_err());
        assert!(tx.open_url("applescript://com.apple.scripteditor").is_err());
        assert!(tx.open_url("https://github.com/fpcMotif/obelisk").is_ok());
    });
    rt.frame(0.0);
    assert_eq!(
        rt.take_url_requests(),
        vec!["https://github.com/fpcMotif/obelisk".to_owned()]
    );
}
