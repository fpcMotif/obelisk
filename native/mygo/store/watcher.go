// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"sync"
	"time"
)

const (
	defaultWatchInterval = 750 * time.Millisecond
	defaultWatchDebounce = 150 * time.Millisecond
)

// WatcherOptions configures pure-Go WAL + PRAGMA data_version polling.
type WatcherOptions struct {
	// Interval controls how often file stats and PRAGMA data_version are polled (default 750ms).
	Interval time.Duration
	// Debounce coalesces bursts of rapid index updates into one ChangeEvent (default 150ms).
	// Set to negative value to disable debouncing.
	Debounce time.Duration
}

// Watcher monitors an Obelisk SQLite database (main file, -wal, -shm) and
// PRAGMA data_version without cgo or OS-specific filesystem hooks.
type Watcher struct {
	store    *Store
	conn     *sql.Conn
	interval time.Duration
	debounce time.Duration

	events    chan ChangeEvent
	cancel    context.CancelFunc
	wg        sync.WaitGroup
	closeOnce sync.Once
	closeErr  error
}

type fileStatSnapshot struct {
	exists  bool
	size    int64
	modTime time.Time
}

type watchBaseline struct {
	dbStat      fileStatSnapshot
	walStat     fileStatSnapshot
	shmStat     fileStatSnapshot
	dataVersion int64
}

// Watch starts a pure-Go Watcher bound to this Store.
// The initial baseline (file stats + PRAGMA data_version) is captured before Watch returns,
// so any write committed after Watch returns is guaranteed to be detected.
func (s *Store) Watch(ctx context.Context, opts WatcherOptions) (*Watcher, error) {
	if s == nil || s.db == nil {
		return nil, fmt.Errorf("cannot watch nil store")
	}

	interval := opts.Interval
	if interval <= 0 {
		interval = defaultWatchInterval
	}
	debounce := opts.Debounce
	if debounce == 0 {
		debounce = defaultWatchDebounce
	} else if debounce < 0 {
		debounce = 0
	}

	// Pin a single read-only connection so PRAGMA data_version remains monotonic
	// across polls (PRAGMA data_version is tracked per SQLite connection).
	conn, err := s.db.Conn(ctx)
	if err != nil {
		return nil, fmt.Errorf("acquire watcher sqlite connection: %w", err)
	}

	baseline := captureBaseline(ctx, conn, s.paths.DBPath)

	watchCtx, cancel := context.WithCancel(ctx)
	w := &Watcher{
		store:    s,
		conn:     conn,
		interval: interval,
		debounce: debounce,
		events:   make(chan ChangeEvent, 1),
		cancel:   cancel,
	}

	w.wg.Add(1)
	go w.loop(watchCtx, baseline)
	return w, nil
}

// Events returns a read-only channel delivering debounced ChangeEvent notifications.
// The channel is closed once the Watcher stops.
func (w *Watcher) Events() <-chan ChangeEvent {
	return w.events
}

// Close stops the watcher goroutine, releases its pinned SQLite connection,
// and closes the Events channel. Close is idempotent.
func (w *Watcher) Close() error {
	if w == nil {
		return nil
	}
	w.closeOnce.Do(func() {
		w.cancel()
		w.wg.Wait()
		if w.conn != nil {
			w.closeErr = w.conn.Close()
		}
	})
	return w.closeErr
}

func (w *Watcher) loop(ctx context.Context, baseline watchBaseline) {
	defer w.wg.Done()
	defer close(w.events)

	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()

	var debounceTimer *time.Timer
	var debounceCh <-chan time.Time
	var pending *ChangeEvent

	stopDebounce := func() {
		if debounceTimer != nil {
			if !debounceTimer.Stop() {
				select {
				case <-debounceTimer.C:
				default:
				}
			}
			debounceTimer = nil
			debounceCh = nil
		}
	}
	defer stopDebounce()

	emit := func(ev ChangeEvent) {
		select {
		case w.events <- ev:
		default:
			// Keep the freshest event if consumer has not drained the previous one.
			select {
			case <-w.events:
			default:
			}
			select {
			case w.events <- ev:
			default:
			}
		}
	}

	for {
		select {
		case <-ctx.Done():
			return

		case <-debounceCh:
			debounceTimer = nil
			debounceCh = nil
			if pending != nil {
				ev := *pending
				pending = nil
				emit(ev)
			}

		case <-ticker.C:
			current := captureBaseline(ctx, w.conn, w.store.paths.DBPath)
			reason, changed := diffBaselines(baseline, current)
			if !changed {
				continue
			}
			baseline = current
			ev := ChangeEvent{
				Timestamp:   time.Now().UTC(),
				DataVersion: current.dataVersion,
				DBModTime:   current.dbStat.modTime,
				DBSize:      current.dbStat.size,
				WALModTime:  current.walStat.modTime,
				WALSize:     current.walStat.size,
				SHMModTime:  current.shmStat.modTime,
				SHMSize:     current.shmStat.size,
				Reason:      reason,
			}
			if w.debounce == 0 {
				emit(ev)
				continue
			}
			pending = &ev
			if debounceTimer == nil {
				debounceTimer = time.NewTimer(w.debounce)
				debounceCh = debounceTimer.C
			} else {
				if !debounceTimer.Stop() {
					select {
					case <-debounceTimer.C:
					default:
					}
				}
				debounceTimer.Reset(w.debounce)
			}
		}
	}
}

func captureBaseline(ctx context.Context, conn *sql.Conn, dbPath string) watchBaseline {
	var dv int64
	if conn != nil && ctx.Err() == nil {
		_ = conn.QueryRowContext(ctx, "PRAGMA data_version").Scan(&dv)
	}
	return watchBaseline{
		dbStat:      statFile(dbPath),
		walStat:     statFile(dbPath + "-wal"),
		shmStat:     statFile(dbPath + "-shm"),
		dataVersion: dv,
	}
}

func statFile(path string) fileStatSnapshot {
	fi, err := os.Stat(path)
	if err != nil {
		return fileStatSnapshot{}
	}
	return fileStatSnapshot{
		exists:  true,
		size:    fi.Size(),
		modTime: fi.ModTime(),
	}
}

func (a fileStatSnapshot) equal(b fileStatSnapshot) bool {
	return a.exists == b.exists && a.size == b.size && a.modTime.Equal(b.modTime)
}

func diffBaselines(prev, cur watchBaseline) (string, bool) {
	if cur.dataVersion != 0 && prev.dataVersion != 0 && cur.dataVersion != prev.dataVersion {
		return "data_version", true
	}
	if !prev.walStat.equal(cur.walStat) {
		return "wal_changed", true
	}
	if !prev.dbStat.equal(cur.dbStat) {
		return "db_changed", true
	}
	if !prev.shmStat.equal(cur.shmStat) {
		return "shm_changed", true
	}
	return "", false
}
