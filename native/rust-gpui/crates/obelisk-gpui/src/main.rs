// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

mod app_view;
mod memories_view;
mod sessions_view;
mod settings_view;
mod text_input;
mod theme;
mod timeline_view;

use std::path::PathBuf;
use std::time::{Duration, Instant};

use gpui::{
    App, Bounds, TitlebarOptions, WindowBounds, WindowOptions, point, prelude::*, px, size,
};
use gpui_platform::application;
use obelisk_store::{
    AssembledToolCall, CatalogueQuery, FtsSearchQuery, ObeliskReadStore, RawMessageRow,
    RawSubagentRow, RawSummaryRow, RawToolCallRow, RawToolResultRow, SessionDetailRows,
    SessionSummary, StorageEngine, StoreError, ToolPresentationKind, ToolResultDetail,
    assemble_session_detail, assemble_subagent_detail, compute_line_diff, format_tool_arg_preview,
    format_tool_body, metadata_never_index_path, project_timeline_items,
    resolve_default_obelisk_paths, watch_obelisk_wal,
};

use crate::app_view::{AppView, QuitApp, register_app_bindings};
use crate::text_input::register_text_input_bindings;

#[derive(Debug, Default, PartialEq, Eq)]
pub struct CliArgs {
    pub smoke_check: bool,
    pub show_help: bool,
    pub db_path: Option<PathBuf>,
}

pub fn parse_cli_args<I, S>(args: I) -> Result<CliArgs, String>
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    let mut parsed = CliArgs::default();
    let mut iter = args.into_iter();
    while let Some(arg) = iter.next() {
        let s = arg.as_ref();
        match s {
            "--smoke-check" => parsed.smoke_check = true,
            "--help" | "-h" => parsed.show_help = true,
            "--db" => {
                let next = iter
                    .next()
                    .ok_or_else(|| "--db requires a path argument".to_string())?;
                parsed.db_path = Some(PathBuf::from(next.as_ref()));
            }
            _ if s.starts_with("--db=") => {
                let val = &s["--db=".len()..];
                if val.is_empty() {
                    return Err("--db=<path> cannot be empty".to_string());
                }
                parsed.db_path = Some(PathBuf::from(val));
            }
            other => {
                return Err(format!("Unknown option `{other}` (try --help)"));
            }
        }
    }
    Ok(parsed)
}

fn build_synthetic_rows() -> SessionDetailRows {
    SessionDetailRows {
        session: Some(SessionSummary {
            id: "smoke-sess-1".to_string(),
            title: Some("Stage 1 GPUI Viewer Smoke Check".to_string()),
            project: Some("obelisk".to_string()),
            project_path: Some("/workspace/obelisk".to_string()),
            started_at: Some("2026-12-17T12:00:00Z".to_string()),
            ended_at: Some("2026-12-17T12:05:00Z".to_string()),
            git_branch: Some("main".to_string()),
            version: Some("0.1.0".to_string()),
            message_count: 2,
            jsonl_path: None,
            source: "claude".to_string(),
        }),
        messages: vec![
            RawMessageRow {
                uuid: "msg-user-1".to_string(),
                session_id: Some("smoke-sess-1".to_string()),
                msg_type: Some("user".to_string()),
                role: Some("user".to_string()),
                timestamp: Some("2026-12-17T12:00:01Z".to_string()),
                text: Some("Verify read-only WAL pragmas and ADR 0007 projection".to_string()),
                visibility: Some("visible".to_string()),
                ..Default::default()
            },
            RawMessageRow {
                uuid: "msg-asst-1:think".to_string(),
                session_id: Some("smoke-sess-1".to_string()),
                msg_type: Some("assistant".to_string()),
                role: Some("assistant".to_string()),
                parent_uuid: Some("msg-user-1".to_string()),
                timestamp: Some("2026-12-17T12:00:02Z".to_string()),
                text: Some("Checking PRAGMA query_only and FTS5 ranking.".to_string()),
                content_type: Some("thinking".to_string()),
                visibility: Some("visible".to_string()),
                ..Default::default()
            },
            RawMessageRow {
                uuid: "msg-asst-1".to_string(),
                session_id: Some("smoke-sess-1".to_string()),
                msg_type: Some("assistant".to_string()),
                role: Some("assistant".to_string()),
                parent_uuid: Some("msg-user-1".to_string()),
                timestamp: Some("2026-12-17T12:00:02Z".to_string()),
                text: Some("Read-only SQLite WAL connection verified.".to_string()),
                visibility: Some("visible".to_string()),
                model: Some("claude-sonnet-4-5".to_string()),
                input_tokens: Some(1250),
                output_tokens: Some(320),
                turn_duration_ms: Some(840),
                ..Default::default()
            },
        ],
        tool_calls: vec![RawToolCallRow {
            id: "toolu-edit-1".to_string(),
            message_uuid: "msg-asst-1".to_string(),
            session_id: Some("smoke-sess-1".to_string()),
            name: "Edit".to_string(),
            presentation: None,
            input_json: Some(
                r#"{"file_path":"src/db.rs","old_string":"let ro = false;","new_string":"let ro = true;"}"#
                    .to_string(),
            ),
            file_path: Some("src/db.rs".to_string()),
        }],
        tool_results: vec![RawToolResultRow {
            tool_use_id: "toolu-edit-1".to_string(),
            message_uuid: Some("msg-toolres-1".to_string()),
            session_id: Some("smoke-sess-1".to_string()),
            content: Some("Updated src/db.rs".to_string()),
            file_path: Some("src/db.rs".to_string()),
            is_error: false,
        }],
        subagents: vec![RawSubagentRow {
            agent_id: "sub-1".to_string(),
            session_id: Some("smoke-sess-1".to_string()),
            parent_tool_use_id: Some("toolu-edit-1".to_string()),
            agent_type: Some("verifier".to_string()),
            description: Some("Verify WAL locks".to_string()),
            duration_ms: Some(410),
            total_tokens: Some(980),
        }],
        workflows: Vec::new(),
        summaries: vec![RawSummaryRow {
            id: "sum-1".to_string(),
            session_id: Some("smoke-sess-1".to_string()),
            timestamp: Some("2026-12-17T12:05:00Z".to_string()),
            source: Some("claude".to_string()),
            content: Some("Verified read-only WAL viewer smoke check.".to_string()),
            visibility: Some("visible".to_string()),
            input_tokens: Some(400),
            output_tokens: Some(80),
        }],
    }
}

pub fn run_smoke_check(db_override: Option<PathBuf>) -> Result<(), String> {
    let total_start = Instant::now();

    let t0 = Instant::now();
    let paths = resolve_default_obelisk_paths().map_err(|e| e.to_string())?;
    let paths_us = t0.elapsed().as_micros();

    let target_db = db_override.unwrap_or_else(|| paths.db_path.clone());
    let marker = metadata_never_index_path(&paths.data_dir);
    let marker_exists = marker.exists();

    println!(
        "[obelisk-gpui --smoke-check] layout={} db_path={} exists={} spotlight_marker={} ({} us)",
        paths.layout.as_str(),
        target_db.display(),
        target_db.exists(),
        marker_exists,
        paths_us
    );

    // 1. In-memory ADR 0007 projection + line diff + tool body benchmark
    let t_diff = Instant::now();
    let diff = compute_line_diff(
        "fn mode() -> &'static str {\n    \"rw\"\n}\n",
        "fn mode() -> &'static str {\n    \"ro_wal\"\n}\n",
        Some("src/db.rs".to_string()),
    );
    let synthetic_call = AssembledToolCall {
        id: "toolu-edit-1".to_string(),
        name: "Edit".to_string(),
        presentation: ToolPresentationKind::Default,
        input_json: Some(
            r#"{"file_path":"src/db.rs","old_string":"let ro = false;","new_string":"let ro = true;"}"#
                .to_string(),
        ),
        arg_preview: format_tool_arg_preview(Some(r#"{"file_path":"src/db.rs"}"#)),
        result: Some(ToolResultDetail {
            tool_use_id: "toolu-edit-1".to_string(),
            message_uuid: "msg-toolres-1".to_string(),
            session_id: "smoke-sess-1".to_string(),
            content: "Updated src/db.rs".to_string(),
            file_path: Some("src/db.rs".to_string()),
            is_error: false,
        }),
        subagent: None,
        workflow: None,
    };
    let formatted_tool = format_tool_body(&synthetic_call);
    let diff_us = t_diff.elapsed().as_micros();

    let t_asm = Instant::now();
    let snapshot = assemble_session_detail(build_synthetic_rows());
    let projected = project_timeline_items(&snapshot.messages);
    let sub_items = assemble_subagent_detail(Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new());
    let asm_us = t_asm.elapsed().as_micros();

    println!(
        "[obelisk-gpui --smoke-check] adr0007_in_memory: diff=(+{}, -{}) tool_variant={:?} items={} projected={} sub_items={} (diff={} us, assemble={} us)",
        diff.additions,
        diff.deletions,
        std::mem::discriminant(&formatted_tool),
        snapshot.items.len(),
        projected.len(),
        sub_items.len(),
        diff_us,
        asm_us,
    );

    // 2. Live read-only SQLite WAL benchmark if DB exists, or safe non-creation verification if absent
    if target_db.exists() {
        let t_open = Instant::now();
        let store = ObeliskReadStore::open_read_only(&target_db).map_err(|e| e.to_string())?;
        let open_us = t_open.elapsed().as_micros();

        let t_pragma = Instant::now();
        let pragmas = store.pragma_diagnostics().map_err(|e| e.to_string())?;
        let pragma_us = t_pragma.elapsed().as_micros();

        let t_cat = Instant::now();
        let catalogue = store
            .query_catalogue(&CatalogueQuery::default())
            .map_err(|e| e.to_string())?;
        let cat_us = t_cat.elapsed().as_micros();

        let t_fts = Instant::now();
        let fts_hits = store
            .search_messages_fts(&FtsSearchQuery {
                query: "obelisk".to_string(),
                ..Default::default()
            })
            .map_err(|e| e.to_string())?;
        let fts_us = t_fts.elapsed().as_micros();

        let t_mem = Instant::now();
        let memories = store.list_memories(true).map_err(|e| e.to_string())?;
        let mem_us = t_mem.elapsed().as_micros();

        let t_stats = Instant::now();
        let stats = store.store_stats().map_err(|e| e.to_string())?;
        let stats_us = t_stats.elapsed().as_micros();

        let t_watch = Instant::now();
        let (_watcher, _rx) =
            watch_obelisk_wal(&target_db, Duration::from_millis(120)).map_err(|e| e.to_string())?;
        let watch_us = t_watch.elapsed().as_micros();

        println!(
            "[obelisk-gpui --smoke-check] sqlite_ro: open={} us | pragmas(ro={}, mode={}, timeout={}ms, cache={}, temp={}, mmap={})={} us",
            open_us,
            pragmas.read_only,
            pragmas.journal_mode,
            pragmas.busy_timeout_ms,
            pragmas.cache_size,
            pragmas.temp_store,
            pragmas.mmap_size,
            pragma_us
        );
        println!(
            "[obelisk-gpui --smoke-check] queries: catalogue(rows={}, total={})={} us | fts_hits={} ({} us) | memories={} ({} us) | stats(db={}B, wal={}B)={} us | wal_watch={} us",
            catalogue.rows.len(),
            catalogue.total,
            cat_us,
            fts_hits.len(),
            fts_us,
            memories.len(),
            mem_us,
            stats.db_bytes,
            stats.wal_bytes,
            stats_us,
            watch_us
        );

        if let Some(first) = catalogue.rows.first() {
            let t_detail = Instant::now();
            let detail = store
                .load_session_detail(&first.id)
                .map_err(|e| e.to_string())?;
            let detail_us = t_detail.elapsed().as_micros();
            println!(
                "[obelisk-gpui --smoke-check] session_detail(id={}, items={}, summaries={})={} us",
                first.id,
                detail.items.len(),
                detail.summaries.len(),
                detail_us
            );
        }
    } else {
        let t_missing = Instant::now();
        let res = ObeliskReadStore::open_read_only(&target_db);
        let missing_us = t_missing.elapsed().as_micros();
        match res {
            Err(StoreError::DatabaseNotFound(_)) => {
                if target_db.exists() {
                    return Err("open_read_only unexpectedly created missing DB file".to_string());
                }
                println!(
                    "[obelisk-gpui --smoke-check] unindexed_guard: verified DatabaseNotFound without side-effect creation ({} us)",
                    missing_us
                );
            }
            Err(other) => {
                return Err(format!("Unexpected error for missing DB: {other}"));
            }
            Ok(_) => {
                return Err("Expected DatabaseNotFound for missing DB path".to_string());
            }
        }
    }

    println!(
        "[obelisk-gpui --smoke-check] PASS total_elapsed={} us",
        total_start.elapsed().as_micros()
    );
    Ok(())
}

fn print_help() {
    println!(
        "obelisk-gpui — Thin, read-only native GPUI viewer for Obelisk\n\n\
         USAGE:\n\
         \x20 obelisk-gpui [--db <path>] [--smoke-check]\n\n\
         OPTIONS:\n\
         \x20 --db <path>      Open a specific Obelisk SQLite database in read-only WAL mode\n\
         \x20 --smoke-check    Run headless store/ADR-0007 verification and micro-benchmarks, then exit 0\n\
         \x20 -h, --help       Show this help message"
    );
}

fn main() {
    let cli = match parse_cli_args(std::env::args().skip(1)) {
        Ok(args) => args,
        Err(err) => {
            eprintln!("error: {err}");
            std::process::exit(2);
        }
    };

    if cli.show_help {
        print_help();
        return;
    }

    if cli.smoke_check {
        if let Err(err) = run_smoke_check(cli.db_path) {
            eprintln!("[obelisk-gpui --smoke-check] FAIL: {err}");
            std::process::exit(1);
        }
        return;
    }

    let paths = match resolve_default_obelisk_paths() {
        Ok(p) => p,
        Err(err) => {
            eprintln!("Failed to resolve Obelisk storage paths: {err}");
            std::process::exit(1);
        }
    };
    let db_override = cli.db_path;

    application().run(move |cx: &mut App| {
        register_app_bindings(cx);
        register_text_input_bindings(cx);
        cx.on_action(|_: &QuitApp, cx| cx.quit());
        cx.on_window_closed(|cx, _window_id| {
            if cx.windows().is_empty() {
                cx.quit();
            }
        })
        .detach();

        let bounds = Bounds::centered(None, size(px(1280.0), px(820.0)), cx);
        let paths_for_window = paths.clone();
        let db_for_window = db_override.clone();

        cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                window_min_size: Some(size(px(860.0), px(540.0))),
                titlebar: Some(TitlebarOptions {
                    title: Some("Obelisk".into()),
                    appears_transparent: true,
                    traffic_light_position: Some(point(px(14.0), px(10.0))),
                }),
                focus: true,
                ..Default::default()
            },
            move |window, cx| {
                cx.new(|cx| AppView::new(paths_for_window, db_for_window, window, cx))
            },
        )
        .detach_and_log_err(cx);

        cx.activate(true);
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cli_flags_accurately() {
        let parsed = parse_cli_args(["--smoke-check", "--db", "/tmp/test-obelisk.sqlite"])
            .expect("valid cli");
        assert!(parsed.smoke_check);
        assert_eq!(
            parsed.db_path,
            Some(PathBuf::from("/tmp/test-obelisk.sqlite"))
        );

        let eq_parsed = parse_cli_args(["--db=/tmp/other.sqlite"]).expect("valid --db=");
        assert!(!eq_parsed.smoke_check);
        assert_eq!(eq_parsed.db_path, Some(PathBuf::from("/tmp/other.sqlite")));

        assert!(parse_cli_args(["--unknown-flag"]).is_err());
    }

    #[test]
    fn headless_smoke_check_succeeds_without_display_server() {
        let missing = PathBuf::from("/nonexistent-obelisk-smoke-dir/obelisk.sqlite");
        run_smoke_check(Some(missing)).expect("headless smoke check must pass");
    }
}
