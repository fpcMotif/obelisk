// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Settings diagnostics snapshot, `.metadata_never_index` Spotlight shield management,
//! and safe `obelisk --build` subprocess execution.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use rusqlite::types::ValueRef;
use rusqlite::{Connection, OptionalExtension};

use crate::catalogue::{query_stats, table_columns};
use crate::db::{StoreDb, read_pragmas, table_exists};
use crate::types::{BuildRunResult, ResolvedPaths, SettingsSnapshot, StoreStats};

static ATOMIC_TEMP_SEQ: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, PartialEq, Eq)]
struct ResolvedCli {
    program: PathBuf,
    prefix_args: Vec<String>,
    display: String,
}

/// Checks whether the repository-local `packages/cli/dist/obelisk.js` bundle exists
/// relative to `CARGO_MANIFEST_DIR`.
pub fn default_repo_cli_fallback() -> Option<PathBuf> {
    let candidate =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../packages/cli/dist/obelisk.js");
    if candidate.is_file() {
        Some(std::fs::canonicalize(&candidate).unwrap_or(candidate))
    } else {
        None
    }
}

fn is_executable_file(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        (meta.permissions().mode() & 0o111) != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn find_on_path(binary: &str) -> Option<PathBuf> {
    let path_os = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path_os) {
        let candidate = dir.join(binary);
        if is_executable_file(&candidate) {
            return Some(candidate);
        }
        #[cfg(windows)]
        for ext in ["exe", "cmd", "bat"] {
            let with_ext = dir.join(format!("{binary}.{ext}"));
            if is_executable_file(&with_ext) {
                return Some(with_ext);
            }
        }
    }
    None
}

fn is_js_script(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| {
            ext.eq_ignore_ascii_case("js")
                || ext.eq_ignore_ascii_case("mjs")
                || ext.eq_ignore_ascii_case("cjs")
        })
}

fn resolve_cli_with(
    obelisk_cli_env: Option<&str>,
    repo_cli_fallback: Option<&Path>,
) -> Option<ResolvedCli> {
    if let Some(raw_cli) = obelisk_cli_env.filter(|val| !val.trim().is_empty()) {
        let cli_path = if Path::new(raw_cli).exists() {
            PathBuf::from(raw_cli)
        } else {
            PathBuf::from(raw_cli.trim())
        };
        if is_js_script(&cli_path) {
            let node = find_on_path("node").unwrap_or_else(|| PathBuf::from("node"));
            let script_str = cli_path.to_string_lossy().into_owned();
            let display = format!("node {} --build", cli_path.display());
            return Some(ResolvedCli {
                program: node,
                prefix_args: vec![script_str],
                display,
            });
        }
        let display = format!("{} --build", cli_path.display());
        return Some(ResolvedCli {
            program: cli_path,
            prefix_args: Vec::new(),
            display,
        });
    }

    if let Some(on_path) = find_on_path("obelisk") {
        let display = format!("{} --build", on_path.display());
        return Some(ResolvedCli {
            program: on_path,
            prefix_args: Vec::new(),
            display,
        });
    }

    if let Some(script) = repo_cli_fallback.filter(|p| p.is_file()) {
        let node = find_on_path("node").unwrap_or_else(|| PathBuf::from("node"));
        let script_str = script.to_string_lossy().into_owned();
        let display = format!("node {} --build", script.display());
        return Some(ResolvedCli {
            program: node,
            prefix_args: vec![script_str],
            display,
        });
    }

    None
}

fn epoch_ms_to_iso8601(ms: i64) -> String {
    let days = ms.div_euclid(86_400_000);
    let rem_ms = ms.rem_euclid(86_400_000);
    let hours = rem_ms / 3_600_000;
    let minutes = (rem_ms % 3_600_000) / 60_000;
    let seconds = (rem_ms % 60_000) / 1_000;
    let millis = rem_ms % 1_000;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if month <= 2 { y + 1 } else { y };

    format!("{year:04}-{month:02}-{day:02}T{hours:02}:{minutes:02}:{seconds:02}.{millis:03}Z")
}

fn format_numeric_epoch(val: f64) -> Option<String> {
    if !val.is_finite() || val <= 0.0 {
        return None;
    }
    let ms = if val >= 100_000_000_000.0 {
        val.round() as i64
    } else {
        (val * 1_000.0).round() as i64
    };
    Some(epoch_ms_to_iso8601(ms))
}

fn read_index_state_marker(conn: &Connection, key: &str) -> Result<Option<String>, String> {
    if !table_exists(conn, "index_state")? {
        return Ok(None);
    }

    let cols = table_columns(conn, "index_state")?;
    let cursor_expr = if cols.iter().any(|c| c == "cursor") {
        "cursor"
    } else {
        "NULL"
    };
    let sql = format!("SELECT mtime, {cursor_expr} FROM index_state WHERE jsonl_path = ?1 LIMIT 1");

    conn.query_row(&sql, [key], |row| {
        let cursor_opt = match row.get_ref(1)? {
            ValueRef::Text(bytes) => {
                let s = String::from_utf8_lossy(bytes).trim().to_string();
                if s.is_empty() { None } else { Some(s) }
            }
            _ => None,
        };

        if let Some(cur) = &cursor_opt
            && (cur.contains('T') || cur.contains('-'))
        {
            return Ok(Some(cur.clone()));
        }

        let mtime_opt = match row.get_ref(0)? {
            ValueRef::Real(val) => format_numeric_epoch(val),
            ValueRef::Integer(val) => format_numeric_epoch(val as f64),
            ValueRef::Text(bytes) => {
                let s = String::from_utf8_lossy(bytes).trim().to_string();
                if s.is_empty() {
                    None
                } else if let Ok(num) = s.parse::<f64>() {
                    format_numeric_epoch(num)
                } else {
                    Some(s)
                }
            }
            _ => None,
        };

        Ok(mtime_opt.or(cursor_opt))
    })
    .optional()
    .map(|opt| opt.flatten())
    .map_err(|err| format!("Failed to read index_state marker {key}: {err}"))
}

fn file_size_bytes(path: &Path) -> i64 {
    std::fs::metadata(path)
        .ok()
        .filter(|meta| meta.is_file())
        .map_or(0, |meta| i64::try_from(meta.len()).unwrap_or(i64::MAX))
}

/// Reads current Settings diagnostics (storage paths, DB/WAL byte sizes, `.metadata_never_index`,
/// active pragmas, stats, `index_state` markers, and resolved CLI command).
pub fn read_settings_snapshot(
    paths: &ResolvedPaths,
    db: &mut StoreDb,
    repo_cli_fallback: Option<&Path>,
) -> Result<SettingsSnapshot, String> {
    let db_path = Path::new(&paths.db_path);
    let wal_path = PathBuf::from(format!("{}-wal", paths.db_path));
    let db_size_bytes = file_size_bytes(db_path);
    let wal_size_bytes = file_size_bytes(&wal_path);
    let metadata_never_index = Path::new(&paths.metadata_never_index_path).exists();
    let cli_env = std::env::var("OBELISK_CLI").ok();
    let cli_resolved = resolve_cli_with(cli_env.as_deref(), repo_cli_fallback).map(|c| c.display);

    match db.connection()? {
        Some(conn) => {
            let pragmas = Some(read_pragmas(conn)?);
            let stats = query_stats(conn)?;
            let daemon_heartbeat_at = read_index_state_marker(conn, "__app_heartbeat__")?;
            let last_build_at = read_index_state_marker(conn, "__app_last_successful_build__")?;
            Ok(SettingsSnapshot {
                paths: paths.clone(),
                db_exists: true,
                db_size_bytes,
                wal_size_bytes,
                metadata_never_index,
                pragmas,
                stats,
                daemon_heartbeat_at,
                last_build_at,
                cli_resolved,
            })
        }
        None => Ok(SettingsSnapshot {
            paths: paths.clone(),
            db_exists: false,
            db_size_bytes: 0,
            wal_size_bytes,
            metadata_never_index,
            pragmas: None,
            stats: StoreStats::default(),
            daemon_heartbeat_at: None,
            last_build_at: None,
            cli_resolved,
        }),
    }
}

/// Ensures `data_dir` exists and atomically creates or removes `<data_dir>/.metadata_never_index`.
pub fn set_metadata_never_index(paths: &ResolvedPaths, enabled: bool) -> Result<bool, String> {
    let data_dir = Path::new(&paths.data_dir);
    let marker_path = Path::new(&paths.metadata_never_index_path);

    std::fs::create_dir_all(data_dir).map_err(|err| {
        format!(
            "Failed to create data directory {}: {err}",
            data_dir.display()
        )
    })?;
    if let Some(parent) = marker_path.parent()
        && parent != data_dir
    {
        std::fs::create_dir_all(parent).map_err(|err| {
            format!(
                "Failed to create parent directory {}: {err}",
                parent.display()
            )
        })?;
    }

    if enabled {
        let seq = ATOMIC_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let pid = std::process::id();
        let parent = marker_path.parent().unwrap_or(data_dir);
        let tmp_path = parent.join(format!(".metadata_never_index.tmp.{pid}.{seq}"));
        std::fs::write(&tmp_path, b"").map_err(|err| {
            format!(
                "Failed to stage temporary marker {}: {err}",
                tmp_path.display()
            )
        })?;
        if let Err(err) = std::fs::rename(&tmp_path, marker_path) {
            let _ = std::fs::remove_file(&tmp_path);
            return Err(format!(
                "Failed to publish {}: {err}",
                marker_path.display()
            ));
        }
    } else {
        match std::fs::remove_file(marker_path) {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => {
                return Err(format!(
                    "Failed to remove {}: {err}",
                    marker_path.display()
                ));
            }
        }
    }

    Ok(marker_path.exists())
}

fn non_empty_trimmed(text: &str) -> Option<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn parse_stdout_envelope(stdout: &str) -> Option<serde_json::Value> {
    let trimmed = stdout.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed)
        && val.is_object()
    {
        return Some(val);
    }
    for line in trimmed.lines().rev() {
        let candidate = line.trim();
        if candidate.starts_with('{')
            && let Ok(val) = serde_json::from_str::<serde_json::Value>(candidate)
            && val.is_object()
        {
            return Some(val);
        }
    }
    None
}

/// Runs `obelisk --build` using an optional explicit `OBELISK_CLI` override, returning a structured
/// `BuildRunResult` without panicking even if the CLI binary is unavailable.
pub fn run_obelisk_build_with_cli(
    paths: &ResolvedPaths,
    custom_home: Option<&str>,
    obelisk_cli_override: Option<&str>,
    repo_cli_fallback: Option<&Path>,
) -> BuildRunResult {
    let started = Instant::now();
    let Some(cli) = resolve_cli_with(obelisk_cli_override, repo_cli_fallback) else {
        return BuildRunResult {
            ok: false,
            exit_code: -1,
            duration_ms: i64::try_from(started.elapsed().as_millis()).unwrap_or(i64::MAX),
            command: "obelisk --build".to_string(),
            sessions_indexed: None,
            messages_indexed: None,
            skipped: false,
            reason: Some(
                "obelisk CLI not found (set OBELISK_CLI, install obelisk on PATH, or build packages/cli/dist/obelisk.js)"
                    .to_string(),
            ),
            stdout: String::new(),
            stderr: "obelisk CLI executable not found".to_string(),
        };
    };

    let mut cmd = Command::new(&cli.program);
    for arg in &cli.prefix_args {
        cmd.arg(arg);
    }
    cmd.arg("--build");

    if let Some(home) = custom_home.filter(|h| !h.trim().is_empty()) {
        cmd.env("OBELISK_HOME", home);
    } else if paths.layout == "custom" {
        cmd.env("OBELISK_HOME", &paths.data_dir);
    }

    match cmd.output() {
        Err(err) => BuildRunResult {
            ok: false,
            exit_code: -1,
            duration_ms: i64::try_from(started.elapsed().as_millis()).unwrap_or(i64::MAX),
            command: cli.display,
            sessions_indexed: None,
            messages_indexed: None,
            skipped: false,
            reason: Some(format!("Failed to execute {}: {err}", cli.program.display())),
            stdout: String::new(),
            stderr: err.to_string(),
        },
        Ok(output) => {
            let duration_ms = i64::try_from(started.elapsed().as_millis()).unwrap_or(i64::MAX);
            let exit_code = output.status.code().unwrap_or(-1);
            let stdout = String::from_utf8_lossy(&output.stdout).into_owned();
            let stderr = String::from_utf8_lossy(&output.stderr).into_owned();

            if let Some(envelope) = parse_stdout_envelope(&stdout) {
                let json_ok = envelope.get("ok").and_then(serde_json::Value::as_bool);
                let sessions_indexed = envelope
                    .get("sessions")
                    .or_else(|| envelope.get("sessions_indexed"))
                    .or_else(|| envelope.get("sessionsIndexed"))
                    .and_then(serde_json::Value::as_i64);
                let messages_indexed = envelope
                    .get("messages")
                    .or_else(|| envelope.get("messages_indexed"))
                    .or_else(|| envelope.get("messagesIndexed"))
                    .and_then(serde_json::Value::as_i64);
                let skipped = envelope
                    .get("skipped")
                    .and_then(serde_json::Value::as_bool)
                    .or_else(|| envelope.get("skip").and_then(serde_json::Value::as_bool))
                    .unwrap_or(false);
                let json_reason = envelope
                    .get("reason")
                    .and_then(serde_json::Value::as_str)
                    .map(ToOwned::to_owned)
                    .or_else(|| {
                        envelope
                            .get("error")
                            .and_then(serde_json::Value::as_str)
                            .map(ToOwned::to_owned)
                    });

                let ok = output.status.success()
                    && json_ok.unwrap_or(true)
                    && envelope.get("error").is_none();
                let reason = json_reason.or_else(|| {
                    if !ok {
                        non_empty_trimmed(&stderr)
                            .or_else(|| Some(format!("Process exited with status {exit_code}")))
                    } else {
                        None
                    }
                });

                BuildRunResult {
                    ok,
                    exit_code,
                    duration_ms,
                    command: cli.display,
                    sessions_indexed,
                    messages_indexed,
                    skipped,
                    reason,
                    stdout,
                    stderr,
                }
            } else {
                let ok = output.status.success();
                let reason = if !ok {
                    non_empty_trimmed(&stderr)
                        .or_else(|| non_empty_trimmed(&stdout))
                        .or_else(|| Some(format!("Process exited with status {exit_code}")))
                } else {
                    None
                };

                BuildRunResult {
                    ok,
                    exit_code,
                    duration_ms,
                    command: cli.display,
                    sessions_indexed: None,
                    messages_indexed: None,
                    skipped: false,
                    reason,
                    stdout,
                    stderr,
                }
            }
        }
    }
}

/// Runs `obelisk --build` resolving the CLI from `OBELISK_CLI`, `PATH`, or `repo_cli_fallback`.
pub fn run_obelisk_build(
    paths: &ResolvedPaths,
    custom_home: Option<&str>,
    repo_cli_fallback: Option<&Path>,
) -> BuildRunResult {
    let cli_env = std::env::var("OBELISK_CLI").ok();
    run_obelisk_build_with_cli(paths, custom_home, cli_env.as_deref(), repo_cli_fallback)
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::{
        epoch_ms_to_iso8601, read_settings_snapshot, run_obelisk_build_with_cli,
        set_metadata_never_index,
    };
    use crate::db::StoreDb;
    use crate::paths::resolve_obelisk_paths_with;

    #[test]
    fn epoch_ms_formats_iso8601_utc() {
        assert_eq!(epoch_ms_to_iso8601(0), "1970-01-01T00:00:00.000Z");
        assert_eq!(
            epoch_ms_to_iso8601(1_765_974_000_123),
            "2025-12-17T12:20:00.123Z"
        );
    }

    #[test]
    fn toggles_metadata_never_index_and_handles_build_runner() {
        let dir = tempfile::tempdir().expect("tempdir");
        let custom_dir = dir.path().join("obelisk-home");
        let custom_str = custom_dir.to_string_lossy().into_owned();

        let paths = resolve_obelisk_paths_with(
            dir.path(),
            |k| {
                if k == "OBELISK_HOME" {
                    Some(custom_str.clone())
                } else {
                    None
                }
            },
            |p| p.exists(),
        )
        .expect("resolve paths");

        assert!(set_metadata_never_index(&paths, true).expect("enable shield"));
        assert!(Path::new(&paths.metadata_never_index_path).exists());

        let mut db = StoreDb::new(Path::new(&paths.db_path).to_path_buf());
        let snap = read_settings_snapshot(&paths, &mut db, None).expect("settings snapshot");
        assert!(!snap.db_exists);
        assert!(snap.metadata_never_index);

        assert!(!set_metadata_never_index(&paths, false).expect("disable shield"));
        assert!(!Path::new(&paths.metadata_never_index_path).exists());

        // Missing binary must return structured error without panicking.
        let missing = run_obelisk_build_with_cli(
            &paths,
            Some(&custom_str),
            Some("/nonexistent/obelisk-binary"),
            None,
        );
        assert!(!missing.ok);
        assert_eq!(missing.exit_code, -1);

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let script = dir.path().join("mock-obelisk");
            std::fs::write(
                &script,
                "#!/bin/sh\necho '{\"ok\":true,\"sessions\":4,\"messages\":15,\"skipped\":false}'\n",
            )
            .expect("write mock script");
            let mut perms = std::fs::metadata(&script).expect("meta").permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&script, perms).expect("chmod");

            let ok_res = run_obelisk_build_with_cli(
                &paths,
                Some(&custom_str),
                Some(script.to_string_lossy().as_ref()),
                None,
            );
            assert!(ok_res.ok);
            assert_eq!(ok_res.exit_code, 0);
            assert_eq!(ok_res.sessions_indexed, Some(4));
            assert_eq!(ok_res.messages_indexed, Some(15));
            assert!(!ok_res.skipped);
        }
    }
}
