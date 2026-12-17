// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use notify::event::{AccessKind, AccessMode};
use notify::{EventKind, RecursiveMode, Watcher};

use crate::StoreError;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WalWatchEvent {
    pub changed_paths: Vec<PathBuf>,
}

enum RawWatchSignal {
    Paths(Vec<PathBuf>),
    Shutdown,
}

pub struct WalWatcherHandle {
    _watcher: Option<notify::RecommendedWatcher>,
    _stop_tx: Option<Sender<RawWatchSignal>>,
    _thread: Option<JoinHandle<()>>,
}

impl Drop for WalWatcherHandle {
    fn drop(&mut self) {
        if let Some(tx) = self._stop_tx.take() {
            let _ = tx.send(RawWatchSignal::Shutdown);
        }
        self._watcher.take();
        if let Some(thread) = self._thread.take() {
            let _ = thread.join();
        }
    }
}

fn is_mutation_event(kind: &EventKind) -> bool {
    match kind {
        EventKind::Access(AccessKind::Close(AccessMode::Write)) => true,
        EventKind::Access(_) => false,
        EventKind::Create(_) | EventKind::Modify(_) | EventKind::Remove(_) | EventKind::Any | EventKind::Other => {
            true
        }
    }
}

fn is_relevant_filename(file_name: &str, db_name: &str, wal_name: &str, shm_name: &str) -> bool {
    file_name == db_name
        || file_name == wal_name
        || file_name == shm_name
        || file_name == "settings.json"
        || Path::new(file_name)
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("md"))
}

fn is_in_target_dir(event_path: &Path, raw_target_dir: &Path, canonical_target_dir: Option<&Path>) -> bool {
    let Some(parent) = event_path.parent() else {
        return false;
    };
    if parent == raw_target_dir {
        return true;
    }
    if let Some(canon_target) = canonical_target_dir {
        if parent == canon_target {
            return true;
        }
        if let Ok(canon_parent) = parent.canonicalize()
            && canon_parent == canon_target
        {
            return true;
        }
    }
    false
}

pub fn watch_obelisk_wal(
    db_path: &Path,
    debounce: Duration,
) -> Result<(WalWatcherHandle, Receiver<WalWatchEvent>), StoreError> {
    let db_name = db_path
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or("obelisk.sqlite")
        .to_string();
    let wal_name = format!("{db_name}-wal");
    let shm_name = format!("{db_name}-shm");

    let target_dir = db_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
        .to_path_buf();

    if !target_dir.exists() {
        // Best-effort creation if parent directory does not exist yet; if read-only,
        // fall back to watching the nearest existing ancestor below.
        let _ = std::fs::create_dir_all(&target_dir);
    }

    let watch_dir = target_dir
        .ancestors()
        .find(|p| p.exists())
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."));

    let canonical_target_dir = target_dir.canonicalize().ok();
    let filter_raw_dir = target_dir.clone();
    let filter_canon_dir = canonical_target_dir.clone();

    let (raw_tx, raw_rx) = mpsc::channel::<RawWatchSignal>();
    let stop_tx = raw_tx.clone();

    let mut watcher = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
        let Ok(event) = res else {
            return;
        };
        if !is_mutation_event(&event.kind) {
            return;
        }

        let mut matched = Vec::new();
        for path in event.paths {
            let Some(fname) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if !is_relevant_filename(fname, &db_name, &wal_name, &shm_name) {
                continue;
            }
            if !is_in_target_dir(&path, &filter_raw_dir, filter_canon_dir.as_deref()) {
                continue;
            }
            matched.push(path);
        }

        if !matched.is_empty() {
            let _ = raw_tx.send(RawWatchSignal::Paths(matched));
        }
    })
    .map_err(|err| StoreError::Io(std::io::Error::other(format!("filesystem watcher init failed: {err}"))))?;

    watcher
        .watch(&watch_dir, RecursiveMode::NonRecursive)
        .map_err(|err| {
            StoreError::Io(std::io::Error::other(format!(
                "failed watching directory {}: {err}",
                watch_dir.display()
            )))
        })?;

    let (out_tx, out_rx) = mpsc::channel::<WalWatchEvent>();

    let thread = std::thread::Builder::new()
        .name("obelisk-wal-watcher".into())
        .spawn(move || {
            let max_coalesce = debounce.saturating_mul(8);
            // Zero-idle-CPU: block until an actual relevant event or shutdown arrives.
            while let Ok(RawWatchSignal::Paths(first_paths)) = raw_rx.recv() {
                let mut changed_paths: Vec<PathBuf> = Vec::new();
                let mut seen: HashSet<PathBuf> = HashSet::new();
                for p in first_paths {
                    if seen.insert(p.clone()) {
                        changed_paths.push(p);
                    }
                }

                let batch_started = Instant::now();
                let mut shutting_down = false;

                loop {
                    let elapsed = batch_started.elapsed();
                    if elapsed >= max_coalesce {
                        break;
                    }
                    let remaining_cap = max_coalesce - elapsed;
                    let wait = debounce.min(remaining_cap);

                    match raw_rx.recv_timeout(wait) {
                        Ok(RawWatchSignal::Paths(more_paths)) => {
                            for p in more_paths {
                                if seen.insert(p.clone()) {
                                    changed_paths.push(p);
                                }
                            }
                        }
                        Ok(RawWatchSignal::Shutdown) | Err(RecvTimeoutError::Disconnected) => {
                            shutting_down = true;
                            break;
                        }
                        Err(RecvTimeoutError::Timeout) => {
                            break;
                        }
                    }
                }

                if shutting_down {
                    break;
                }

                if !changed_paths.is_empty()
                    && out_tx.send(WalWatchEvent { changed_paths }).is_err()
                {
                    break;
                }
            }
        })
        .map_err(StoreError::Io)?;

    Ok((
        WalWatcherHandle {
            _watcher: Some(watcher),
            _stop_tx: Some(stop_tx),
            _thread: Some(thread),
        },
        out_rx,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_wal_modification_triggers_coalesced_event_and_handle_drop_shuts_down_cleanly() {
        let dir = tempfile::tempdir().expect("tempdir");
        let db_path = dir.path().join("obelisk.sqlite");
        let wal_path = dir.path().join("obelisk.sqlite-wal");
        let unrelated_path = dir.path().join("unrelated.tmp");

        std::fs::write(&db_path, b"header").expect("seed db");

        let (handle, rx) =
            watch_obelisk_wal(&db_path, Duration::from_millis(40)).expect("start wal watcher");

        // On macOS, FSEvents delivers recent pre-watch directory journal entries (such as
        // `seed db` above) asynchronously shortly after FSEventStreamStart. Allow that initial
        // seed flush to settle and drain before testing unrelated-file filtering.
        std::thread::sleep(Duration::from_millis(350));
        while rx.try_recv().is_ok() {}

        // Unrelated file writes in the same directory must not trigger a WalWatchEvent.
        std::fs::write(&unrelated_path, b"noise").expect("write unrelated");
        if let Ok(unexpected) = rx.recv_timeout(Duration::from_millis(150)) {
            panic!(
                "unrelated file must be filtered out, but received event: {:?}",
                unexpected.changed_paths
            );
        }

        // Multiple rapid WAL & markdown writes within debounce window coalesce into one event,
        // and any preceding unrelated file must still never appear in changed_paths.
        let note_path = dir.path().join("memory.md");
        std::fs::write(&unrelated_path, b"more-noise").expect("write unrelated 2");
        std::fs::write(&wal_path, b"frame-1").expect("write wal 1");
        std::fs::write(&wal_path, b"frame-2").expect("write wal 2");
        std::fs::write(&note_path, b"# note").expect("write md");

        let event = rx
            .recv_timeout(Duration::from_secs(4))
            .expect("receive coalesced wal watch event");

        let names: Vec<String> = event
            .changed_paths
            .iter()
            .filter_map(|p| p.file_name().and_then(|n| n.to_str()).map(str::to_owned))
            .collect();
        assert!(
            !names.iter().any(|n| n == "unrelated.tmp"),
            "unrelated.tmp must never leak into changed_paths, got {names:?}"
        );
        assert!(
            names.iter().any(|n| n == "obelisk.sqlite-wal"),
            "expected obelisk.sqlite-wal in changed_paths, got {names:?}"
        );
        // Ensure deduplication: obelisk.sqlite-wal should appear at most once in the coalesced batch.
        let wal_count = names.iter().filter(|n| n.as_str() == "obelisk.sqlite-wal").count();
        assert_eq!(wal_count, 1, "changed_paths must be deduplicated");

        // Dropping WalWatcherHandle must stop the background thread and disconnect the receiver cleanly.
        drop(handle);
        match rx.recv_timeout(Duration::from_secs(2)) {
            Err(RecvTimeoutError::Disconnected) => {}
            Ok(_) => {
                // Drain at most one already-buffered event before disconnection.
                assert_eq!(
                    rx.recv_timeout(Duration::from_secs(2)),
                    Err(RecvTimeoutError::Disconnected)
                );
            }
            Err(RecvTimeoutError::Timeout) => {
                panic!("watcher thread did not shut down after dropping WalWatcherHandle");
            }
        }
    }
}
