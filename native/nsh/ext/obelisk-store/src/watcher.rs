// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Zero-idle-CPU OS-native directory watcher (`FSEvents` on macOS, `inotify` on Linux)
//! debouncing WAL, `.metadata_never_index`, and `settings.json` changes over 120ms.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, UNIX_EPOCH};

use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use tokio::sync::mpsc::{UnboundedReceiver, unbounded_channel};

use crate::db::StoreDb;
use crate::types::{ResolvedPaths, WatchEvent};

const DEBOUNCE_WINDOW: Duration = Duration::from_millis(120);

enum WorkerMsg {
    Notify(notify::Result<Event>),
    Stop,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
struct FileStamp {
    exists: bool,
    len: u64,
    mtime_ns: i128,
}

impl FileStamp {
    fn read(path: &Path) -> Self {
        match std::fs::metadata(path) {
            Ok(meta) if meta.is_file() => {
                let mtime_ns = meta
                    .modified()
                    .ok()
                    .and_then(|ts| ts.duration_since(UNIX_EPOCH).ok())
                    .map_or(0, |dur| dur.as_nanos() as i128);
                Self {
                    exists: true,
                    len: meta.len(),
                    mtime_ns,
                }
            }
            _ => Self::default(),
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
struct WatchStateTuple {
    db: FileStamp,
    wal: FileStamp,
    metadata_exists: bool,
    settings: FileStamp,
    data_version: i64,
}

fn capture_state_tuple(
    db_path: &Path,
    wal_path: &Path,
    metadata_path: &Path,
    settings_path: &Path,
    watcher_db: &mut StoreDb,
) -> WatchStateTuple {
    let db = FileStamp::read(db_path);
    let wal = FileStamp::read(wal_path);
    let metadata_exists = metadata_path.exists();
    let settings = FileStamp::read(settings_path);

    let data_version = if db.exists {
        watcher_db.refresh_if_needed();
        match watcher_db.connection() {
            Ok(Some(conn)) => {
                let _ = conn.query_row("PRAGMA schema_version;", [], |row| row.get::<_, i64>(0));
                conn.query_row("PRAGMA data_version;", [], |row| row.get::<_, i64>(0))
                    .unwrap_or(0)
            }
            _ => 0,
        }
    } else {
        watcher_db.invalidate();
        0
    };

    WatchStateTuple {
        db,
        wal,
        metadata_exists,
        settings,
        data_version,
    }
}

fn nearest_existing_ancestor(target: &Path) -> Option<PathBuf> {
    target
        .ancestors()
        .find(|ancestor| !ancestor.as_os_str().is_empty() && ancestor.exists())
        .map(Path::to_path_buf)
}

fn is_relevant_filename(name: &str) -> bool {
    matches!(
        name,
        "obelisk.sqlite"
            | "obelisk.sqlite-wal"
            | "obelisk.sqlite-shm"
            | ".metadata_never_index"
            | "settings.json"
    )
}

fn path_priority(path: &Path) -> u8 {
    match path.file_name().and_then(|n| n.to_str()) {
        Some("obelisk.sqlite" | "obelisk.sqlite-wal") => 4,
        Some(".metadata_never_index" | "settings.json") => 3,
        Some("obelisk.sqlite-shm") => 1,
        _ => 2,
    }
}

fn relevant_event_path(event: &Event, data_dir: &Path, config_dir: &Path) -> Option<PathBuf> {
    if matches!(event.kind, EventKind::Access(_)) {
        return None;
    }
    if event.paths.is_empty() {
        return Some(data_dir.to_path_buf());
    }

    let mut best: Option<(u8, &PathBuf)> = None;
    for path in &event.paths {
        let matches_file = path
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(is_relevant_filename);
        let matches_dir_chain =
            path == data_dir || path == config_dir || data_dir.starts_with(path);

        if matches_file || matches_dir_chain {
            let prio = path_priority(path);
            if best.is_none_or(|(best_prio, _)| prio >= best_prio) {
                best = Some((prio, path));
            }
        }
    }

    best.map(|(_, p)| p.clone())
}

fn sync_watch_targets(
    watcher: &mut RecommendedWatcher,
    data_dir: &Path,
    config_dir: &Path,
    watched_data: &mut Option<PathBuf>,
    watched_config: &mut Option<PathBuf>,
) -> bool {
    let mut retargeted = false;

    let desired_data = nearest_existing_ancestor(data_dir);
    if desired_data != *watched_data {
        if let Some(prev) = watched_data.take()
            && watched_config.as_ref() != Some(&prev)
        {
            let _ = watcher.unwatch(&prev);
        }
        if let Some(next) = &desired_data
            && watched_config.as_ref() != Some(next)
            && watcher.watch(next, RecursiveMode::NonRecursive).is_ok()
        {
            *watched_data = Some(next.clone());
            retargeted = true;
        } else if desired_data == *watched_config {
            *watched_data = desired_data;
            retargeted = true;
        }
    }

    let desired_config = if config_dir != data_dir && config_dir.exists() {
        Some(config_dir.to_path_buf())
    } else {
        None
    };

    if desired_config != *watched_config {
        if let Some(prev) = watched_config.take()
            && watched_data.as_ref() != Some(&prev)
        {
            let _ = watcher.unwatch(&prev);
        }
        if let Some(next) = &desired_config
            && (watched_data.as_ref() == Some(next)
                || watcher.watch(next, RecursiveMode::NonRecursive).is_ok())
        {
            *watched_config = Some(next.clone());
            retargeted = true;
        }
    }

    retargeted
}

/// Handle owning the live OS watcher and debounce worker thread.
pub struct WatcherHandle {
    stopped: Arc<AtomicBool>,
    control_tx: Mutex<Option<mpsc::Sender<WorkerMsg>>>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl WatcherHandle {
    /// Stops the background `notify` watcher and joins the debounce thread cleanly.
    pub fn stop(&self) {
        self.stopped.store(true, Ordering::SeqCst);
        if let Ok(mut tx_guard) = self.control_tx.lock()
            && let Some(tx) = tx_guard.take()
        {
            let _ = tx.send(WorkerMsg::Stop);
        }
        if let Ok(mut worker_guard) = self.worker.lock()
            && let Some(handle) = worker_guard.take()
            && handle.thread().id() != thread::current().id()
        {
            let _ = handle.join();
        }
    }
}

impl Drop for WatcherHandle {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Starts a live `notify::RecommendedWatcher` over `data_dir` (or its nearest existing ancestor)
/// and `config_dir`, streaming debounced, deduplicated `WatchEvent`s.
pub fn start_live_watcher(
    paths: &ResolvedPaths,
) -> Result<(WatcherHandle, UnboundedReceiver<WatchEvent>), String> {
    let data_dir = PathBuf::from(&paths.data_dir);
    let config_dir = PathBuf::from(&paths.config_dir);
    let db_path = PathBuf::from(&paths.db_path);
    let wal_path = PathBuf::from(format!("{}-wal", paths.db_path));
    let metadata_path = PathBuf::from(&paths.metadata_never_index_path);
    let settings_path = PathBuf::from(&paths.settings_path);

    let (msg_tx, msg_rx) = mpsc::channel::<WorkerMsg>();
    let notify_tx = msg_tx.clone();

    let mut watcher = notify::recommended_watcher(move |res: notify::Result<Event>| {
        let _ = notify_tx.send(WorkerMsg::Notify(res));
    })
    .map_err(|err| format!("Failed to initialize OS file watcher: {err}"))?;

    let mut watched_data: Option<PathBuf> = None;
    let mut watched_config: Option<PathBuf> = None;

    if let Some(initial_data_target) = nearest_existing_ancestor(&data_dir) {
        watcher
            .watch(&initial_data_target, RecursiveMode::NonRecursive)
            .map_err(|err| {
                format!(
                    "Failed to watch {}: {err}",
                    initial_data_target.display()
                )
            })?;
        watched_data = Some(initial_data_target);
    }

    if config_dir != data_dir && config_dir.exists() {
        if watched_data.as_ref() != Some(&config_dir) {
            watcher
                .watch(&config_dir, RecursiveMode::NonRecursive)
                .map_err(|err| {
                    format!("Failed to watch config_dir {}: {err}", config_dir.display())
                })?;
        }
        watched_config = Some(config_dir.clone());
    }

    let (event_tx, event_rx) = unbounded_channel::<WatchEvent>();
    let stopped = Arc::new(AtomicBool::new(false));
    let thread_stopped = Arc::clone(&stopped);

    let mut watcher_db = StoreDb::new(db_path.clone());
    let mut last_tuple = capture_state_tuple(
        &db_path,
        &wal_path,
        &metadata_path,
        &settings_path,
        &mut watcher_db,
    );

    let join_handle = thread::Builder::new()
        .name("obelisk-store-watcher".to_string())
        .spawn(move || {
            // Keep `watcher` alive inside the worker thread until exit.
            let mut active_watcher = watcher;

            let mut revision: u32 = 0;
            let mut pending_deadline: Option<Instant> = None;
            let mut pending_path: Option<PathBuf> = None;

            loop {
                if thread_stopped.load(Ordering::Relaxed) {
                    break;
                }

                let incoming = match pending_deadline {
                    None => match msg_rx.recv() {
                        Ok(msg) => Some(msg),
                        Err(_) => break,
                    },
                    Some(deadline) => {
                        let wait = deadline.saturating_duration_since(Instant::now());
                        if wait.is_zero() {
                            None
                        } else {
                            match msg_rx.recv_timeout(wait) {
                                Ok(msg) => Some(msg),
                                Err(mpsc::RecvTimeoutError::Timeout) => None,
                                Err(mpsc::RecvTimeoutError::Disconnected) => break,
                            }
                        }
                    }
                };

                match incoming {
                    Some(WorkerMsg::Stop) => break,
                    Some(WorkerMsg::Notify(Ok(event))) => {
                        let retargeted = sync_watch_targets(
                            &mut active_watcher,
                            &data_dir,
                            &config_dir,
                            &mut watched_data,
                            &mut watched_config,
                        );

                        if let Some(rel_path) = relevant_event_path(&event, &data_dir, &config_dir)
                        {
                            let replace = pending_path
                                .as_ref()
                                .is_none_or(|cur| path_priority(&rel_path) >= path_priority(cur));
                            if replace {
                                pending_path = Some(rel_path);
                            }
                            if pending_deadline.is_none() {
                                pending_deadline = Some(Instant::now() + DEBOUNCE_WINDOW);
                            }
                        } else if retargeted {
                            if pending_path.is_none() {
                                pending_path = Some(data_dir.clone());
                            }
                            if pending_deadline.is_none() {
                                pending_deadline = Some(Instant::now() + DEBOUNCE_WINDOW);
                            }
                        }
                    }
                    Some(WorkerMsg::Notify(Err(_))) => {}
                    None => {
                        // Debounce window elapsed: inspect state and emit only if changed.
                        let _ = sync_watch_targets(
                            &mut active_watcher,
                            &data_dir,
                            &config_dir,
                            &mut watched_data,
                            &mut watched_config,
                        );
                        let trigger_path = pending_path
                            .take()
                            .unwrap_or_else(|| db_path.clone());
                        pending_deadline = None;

                        let next_tuple = capture_state_tuple(
                            &db_path,
                            &wal_path,
                            &metadata_path,
                            &settings_path,
                            &mut watcher_db,
                        );

                        if next_tuple != last_tuple {
                            last_tuple = next_tuple;
                            revision = revision.saturating_add(1);
                            let watch_event = WatchEvent {
                                revision,
                                changed_path: trigger_path.to_string_lossy().into_owned(),
                                db_exists: next_tuple.db.exists,
                                data_version: next_tuple.data_version,
                            };
                            if event_tx.send(watch_event).is_err() {
                                break;
                            }
                        }
                    }
                }
            }
        })
        .map_err(|err| format!("Failed to spawn live watcher thread: {err}"))?;

    let handle = WatcherHandle {
        stopped,
        control_tx: Mutex::new(Some(msg_tx)),
        worker: Mutex::new(Some(join_handle)),
    };

    Ok((handle, event_rx))
}

#[cfg(test)]
mod tests {
    use std::path::Path;
    use std::time::Duration;

    use rusqlite::Connection;

    use super::start_live_watcher;
    use crate::paths::resolve_obelisk_paths_with;
    use crate::settings::set_metadata_never_index;

    #[test]
    fn watches_missing_data_dir_then_emits_on_wal_writes_and_stops_cleanly() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .expect("tokio test rt");

        let dir = tempfile::tempdir().expect("tempdir");
        let future_home = dir.path().join("uncreated-obelisk-home");
        let future_str = future_home.to_string_lossy().into_owned();

        let paths = resolve_obelisk_paths_with(
            dir.path(),
            |k| {
                if k == "OBELISK_HOME" {
                    Some(future_str.clone())
                } else {
                    None
                }
            },
            |p| p.exists(),
        )
        .expect("resolve paths");

        let (handle, mut rx) = start_live_watcher(&paths).expect("start watcher");

        // Create data_dir and `.metadata_never_index` after watcher started on ancestor.
        set_metadata_never_index(&paths, true).expect("create shield");

        let first = rt.block_on(async {
            tokio::time::timeout(Duration::from_secs(3), rx.recv())
                .await
                .expect("first watch event timeout")
                .expect("channel open")
        });
        assert_eq!(first.revision, 1);
        assert!(!first.db_exists);

        // Initialize WAL database and commit a row.
        let db_path = Path::new(&paths.db_path);
        {
            let writer = Connection::open(db_path).expect("open writer");
            writer
                .execute_batch(
                    "PRAGMA journal_mode = WAL;
                     CREATE TABLE sessions (id TEXT PRIMARY KEY, title TEXT);
                     INSERT INTO sessions (id, title) VALUES ('s1', 'First');",
                )
                .expect("seed wal db");
        }

        let second = rt.block_on(async {
            tokio::time::timeout(Duration::from_secs(3), rx.recv())
                .await
                .expect("second watch event timeout")
                .expect("channel open")
        });
        assert!(second.revision >= 2);
        assert!(second.db_exists);
        assert!(second.data_version >= 1);

        // Append a WAL commit without checkpointing main DB file.
        let writer = Connection::open(db_path).expect("reopen writer");
        writer
            .execute(
                "INSERT INTO sessions (id, title) VALUES ('s2', 'Live WAL Turn')",
                [],
            )
            .expect("insert live turn");

        let third = rt.block_on(async {
            tokio::time::timeout(Duration::from_secs(3), rx.recv())
                .await
                .expect("third watch event timeout")
                .expect("channel open")
        });
        assert!(third.revision > second.revision);
        assert!(third.db_exists);

        drop(writer);
        handle.stop();
    }
}
