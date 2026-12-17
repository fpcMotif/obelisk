// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::path::PathBuf;
use std::process::Command;
use std::sync::{Arc, Mutex};

use rusqlite::Connection;

use crate::StoreResult;
use crate::conn::{ObeliskStore, wal_sidecar_path};
use crate::types::{
    BuildCommandRunner, BuildRunOutput, IndexHealthSnapshot, ObeliskPaths, ObeliskStorageLayout,
    StoreOpenConfig,
};

const APP_HEARTBEAT_FRESH_MS: f64 = 60_000.0;

pub fn check_spotlight_marker(paths: &ObeliskPaths) -> bool {
    paths.spotlight_marker_path.is_file()
}

pub fn ensure_spotlight_marker(paths: &ObeliskPaths) -> std::io::Result<PathBuf> {
    std::fs::create_dir_all(&paths.data_dir)?;
    std::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(&paths.spotlight_marker_path)?;
    Ok(paths.spotlight_marker_path.clone())
}

fn populate_index_state_health(
    conn: &Connection,
    now_epoch_ms: f64,
    health: &mut IndexHealthSnapshot,
) {
    if let Ok(mut stmt) = conn.prepare(
        "SELECT jsonl_path, mtime
         FROM index_state
         WHERE jsonl_path IN ('__app_heartbeat__', '__last_build__', '__app_last_successful_build__')",
    ) && let Ok(rows) = stmt.query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, Option<f64>>(1)?))
    }) {
        for entry in rows.flatten() {
            match entry.0.as_str() {
                "__last_build__" => health.last_build_ms = entry.1,
                "__app_last_successful_build__" => health.app_last_successful_build_ms = entry.1,
                "__app_heartbeat__" => {
                    health.app_heartbeat_ms = entry.1;
                    if let Some(hb) = entry.1 {
                        health.daemon_active =
                            hb > 0.0 && (now_epoch_ms - hb) < APP_HEARTBEAT_FRESH_MS;
                    }
                }
                _ => {}
            }
        }
    }

    if let Ok(count) = conn.query_row(
        r"SELECT COUNT(*) FROM index_state WHERE jsonl_path NOT LIKE '\_\_%\_\_' ESCAPE '\'",
        [],
        |r| r.get::<_, i64>(0),
    ) {
        health.tracked_unit_count = usize::try_from(count).unwrap_or(0);
    }
}

/// Inspects `index_state` sentinels and `.metadata_never_index` strictly read-only.
/// Never writes `__app_heartbeat__`, preserving ADR-0006 CLI/daemon write arbitration.
pub fn load_index_health_for_paths(
    paths: &ObeliskPaths,
    store: Option<&ObeliskStore>,
    now_epoch_ms: f64,
) -> IndexHealthSnapshot {
    let db_meta = std::fs::metadata(&paths.db_path).ok();
    let wal_size_bytes = std::fs::metadata(wal_sidecar_path(&paths.db_path))
        .map(|m| m.len())
        .unwrap_or(0);

    let mut health = IndexHealthSnapshot {
        db_exists: db_meta.is_some(),
        db_size_bytes: db_meta.as_ref().map(|m| m.len()).unwrap_or(0),
        wal_size_bytes,
        spotlight_excluded: check_spotlight_marker(paths),
        ..IndexHealthSnapshot::default()
    };

    if let Some(open_store) = store {
        populate_index_state_health(&open_store.conn, now_epoch_ms, &mut health);
    } else if db_meta.is_some()
        && let Ok(temp_store) =
            ObeliskStore::open_with_paths(paths.clone(), StoreOpenConfig::default())
    {
        populate_index_state_health(&temp_store.conn, now_epoch_ms, &mut health);
    }

    health
}

impl ObeliskStore {
    pub fn load_index_health(&self, now_epoch_ms: f64) -> StoreResult<IndexHealthSnapshot> {
        Ok(load_index_health_for_paths(
            &self.paths,
            Some(self),
            now_epoch_ms,
        ))
    }
}

#[derive(Debug, Clone, Default)]
pub struct ProcessBuildRunner {
    pub cli_override: Option<PathBuf>,
}

impl ProcessBuildRunner {
    pub fn new(cli_override: Option<PathBuf>) -> Self {
        Self { cli_override }
    }

    pub fn resolve_cli_program(&self) -> PathBuf {
        if let Some(override_bin) = self
            .cli_override
            .as_ref()
            .filter(|p| !p.as_os_str().is_empty())
        {
            return override_bin.clone();
        }
        if let Some(bin) = std::env::var_os("OBELISK_BIN").filter(|v| !v.is_empty()) {
            return PathBuf::from(bin);
        }
        if let Some(bin) = std::env::var_os("OBELISK_CLI_BIN").filter(|v| !v.is_empty()) {
            return PathBuf::from(bin);
        }
        PathBuf::from("obelisk")
    }
}

fn parse_cli_json_envelope(stdout: &str) -> Option<serde_json::Value> {
    let trimmed = stdout.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(trimmed) {
        return Some(val);
    }
    for line in trimmed.lines().rev() {
        let candidate = line.trim();
        if candidate.starts_with('{')
            && let Ok(val) = serde_json::from_str::<serde_json::Value>(candidate)
        {
            return Some(val);
        }
    }
    None
}

impl BuildCommandRunner for ProcessBuildRunner {
    fn run_build(&self, paths: &ObeliskPaths) -> Result<BuildRunOutput, String> {
        let program = self.resolve_cli_program();
        // Spawn directly without a shell (`sh -c`) to eliminate command injection risks.
        let mut cmd = Command::new(&program);
        cmd.arg("--build");

        match paths.layout {
            ObeliskStorageLayout::Custom => {
                cmd.env("OBELISK_HOME", &paths.data_dir);
            }
            ObeliskStorageLayout::Xdg => {
                cmd.env_remove("OBELISK_HOME");
                cmd.env("OBELISK_USE_XDG", "1");
                if let Some(xdg_cfg) = paths.config_dir.parent() {
                    cmd.env("XDG_CONFIG_HOME", xdg_cfg);
                }
                if let Some(xdg_data) = paths.data_dir.parent() {
                    cmd.env("XDG_DATA_HOME", xdg_data);
                }
            }
            ObeliskStorageLayout::Legacy => {
                cmd.env_remove("OBELISK_HOME");
                cmd.env_remove("OBELISK_USE_XDG");
                if let Some(home) = paths.data_dir.parent() {
                    cmd.env("HOME", home);
                }
            }
        }

        let output = cmd
            .output()
            .map_err(|err| format!("Failed to run `{}` --build: {err}", program.display()))?;

        let exit_code = output.status.code();
        let stdout = String::from_utf8_lossy(&output.stdout).into_owned();
        let stderr = String::from_utf8_lossy(&output.stderr).into_owned();
        let envelope = parse_cli_json_envelope(&stdout);

        let ok_field = envelope
            .as_ref()
            .and_then(|v| v.get("ok"))
            .and_then(serde_json::Value::as_bool);
        let db_field = envelope
            .as_ref()
            .and_then(|v| v.get("db"))
            .and_then(serde_json::Value::as_str)
            .map(str::to_string);
        let err_field = envelope
            .as_ref()
            .and_then(|v| v.get("error"))
            .and_then(serde_json::Value::as_str)
            .map(str::to_string);

        let ok = output.status.success() && err_field.is_none() && ok_field != Some(false);
        let summary_message = if ok {
            let trimmed_stderr = stderr.trim();
            if trimmed_stderr.is_empty() {
                "Index rebuilt successfully".to_string()
            } else {
                let first_warn = trimmed_stderr.lines().next().unwrap_or(trimmed_stderr);
                format!("Index rebuilt ({first_warn})")
            }
        } else if let Some(err_msg) = err_field {
            err_msg
        } else if !stderr.trim().is_empty() {
            stderr.trim().to_string()
        } else {
            format!(
                "`{}` --build exited with code {}",
                program.display(),
                exit_code
                    .map(|c| c.to_string())
                    .unwrap_or_else(|| "signal".to_string())
            )
        };

        Ok(BuildRunOutput {
            ok,
            exit_code,
            db_path: db_field.or_else(|| {
                if ok {
                    Some(paths.db_path.to_string_lossy().into_owned())
                } else {
                    None
                }
            }),
            stdout,
            stderr,
            summary_message,
        })
    }
}

type FakeBuildHandler = dyn Fn(&ObeliskPaths) -> Result<BuildRunOutput, String> + Send + Sync;

pub struct FakeBuildRunner {
    calls: Arc<Mutex<Vec<ObeliskPaths>>>,
    handler: Arc<FakeBuildHandler>,
}

impl FakeBuildRunner {
    pub fn with_handler(
        handler: impl Fn(&ObeliskPaths) -> Result<BuildRunOutput, String> + Send + Sync + 'static,
    ) -> Self {
        Self {
            calls: Arc::new(Mutex::new(Vec::new())),
            handler: Arc::new(handler),
        }
    }

    pub fn succeeding(on_run: impl Fn(&ObeliskPaths) + Send + Sync + 'static) -> Self {
        Self::with_handler(move |paths| {
            on_run(paths);
            let db_str = paths.db_path.to_string_lossy().into_owned();
            let stdout = serde_json::json!({
                "ok": true,
                "db": db_str,
            })
            .to_string();
            Ok(BuildRunOutput {
                ok: true,
                exit_code: Some(0),
                db_path: Some(db_str),
                stdout,
                stderr: String::new(),
                summary_message: "Index rebuilt successfully".to_string(),
            })
        })
    }

    pub fn failing(message: impl Into<String>) -> Self {
        let msg = message.into();
        Self::with_handler(move |_| Err(msg.clone()))
    }

    pub fn call_count(&self) -> usize {
        self.calls.lock().map(|g| g.len()).unwrap_or(0)
    }

    pub fn recorded_calls(&self) -> Vec<ObeliskPaths> {
        self.calls.lock().map(|g| g.clone()).unwrap_or_default()
    }
}

impl BuildCommandRunner for FakeBuildRunner {
    fn run_build(&self, paths: &ObeliskPaths) -> Result<BuildRunOutput, String> {
        if let Ok(mut guard) = self.calls.lock() {
            guard.push(paths.clone());
        }
        (self.handler)(paths)
    }
}
