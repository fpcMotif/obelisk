// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/liustack/sqlite"
)

const (
	// DriverName identifies the pure-Go SQLite driver used by Store.
	DriverName = "github.com/liustack/sqlite"
	// DriverVersion records the module version pinned in go.mod.
	DriverVersion = "v0.10.0"

	defaultMaxOpenConns    = 4
	defaultMaxIdleConns    = 1
	defaultConnMaxIdleTime = 15 * time.Second

	defaultBusyTimeoutMs = 250
	defaultCacheSizeKB   = -16000
	defaultMmapSizeBytes = 67108864 // 64 MiB bounded mmap
)

var (
	// ErrDBNotFound is returned by Open when obelisk.sqlite does not exist.
	ErrDBNotFound = errors.New("obelisk database not found")
	// ErrNotFound is returned when a requested session, subagent, or memory does not exist.
	ErrNotFound = errors.New("record not found")
)

// OpenOptions configures how Store opens an existing obelisk.sqlite database.
type OpenOptions struct {
	// DBPath opens a specific obelisk.sqlite path directly instead of resolving paths.
	DBPath string
	// PathOptions is used when DBPath is empty to resolve paths via ResolvePaths.
	PathOptions PathOptions
	// MaxOpenConns overrides the pool cap (default 4).
	MaxOpenConns int
	// MaxIdleConns overrides idle connections kept in the pool (default 1).
	MaxIdleConns int
	// ConnMaxIdleTime overrides idle connection eviction duration (default 15s).
	ConnMaxIdleTime time.Duration
}

type schemaCapabilities struct {
	hasSessionStartedBy  bool
	hasMessageHarness    bool
	hasMemoryBody        bool
	hasMemoryUpdatedAt   bool
	hasMemoryContentHash bool
	hasMemoriesTable     bool
	hasMemoriesFTS       bool
	hasMessagesFTS       bool
}

// Store is a strictly read-only handle over an existing Obelisk SQLite database.
// It never opens, writes, or locks writer.lock.sqlite, never mutates index_state,
// and never runs schema migrations.
type Store struct {
	db            *sql.DB
	paths         ObeliskPaths
	driverName    string
	driverVersion string
	caps          schemaCapabilities
}

// Open opens an existing obelisk.sqlite in strict read-only WAL mode using
// github.com/liustack/sqlite. It never creates missing database files.
func Open(ctx context.Context, opts OpenOptions) (*Store, error) {
	paths, err := resolveOpenPaths(opts)
	if err != nil {
		return nil, err
	}

	fi, err := os.Stat(paths.DBPath)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("%w: %s", ErrDBNotFound, paths.DBPath)
		}
		return nil, fmt.Errorf("stat obelisk database %s: %w", paths.DBPath, err)
	}
	if fi.IsDir() {
		return nil, fmt.Errorf("obelisk database path is a directory: %s", paths.DBPath)
	}

	dsn := buildReadOnlyDSN(paths.DBPath)
	connector, err := sqlite.NewConnector(dsn)
	if err != nil {
		return nil, fmt.Errorf("create sqlite read-only connector: %w", err)
	}

	db := sql.OpenDB(connector)
	maxOpen := opts.MaxOpenConns
	if maxOpen <= 0 {
		maxOpen = defaultMaxOpenConns
	}
	maxIdle := opts.MaxIdleConns
	if maxIdle <= 0 {
		maxIdle = defaultMaxIdleConns
	}
	if maxIdle > maxOpen {
		maxIdle = maxOpen
	}
	idleTime := opts.ConnMaxIdleTime
	if idleTime <= 0 {
		idleTime = defaultConnMaxIdleTime
	}

	db.SetMaxOpenConns(maxOpen)
	db.SetMaxIdleConns(maxIdle)
	db.SetConnMaxIdleTime(idleTime)
	db.SetConnMaxLifetime(0)

	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("open obelisk database %s: %w", paths.DBPath, err)
	}

	s := &Store{
		db:            db,
		paths:         paths,
		driverName:    DriverName,
		driverVersion: DriverVersion,
	}
	if err := s.introspectSchema(ctx); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

// Close closes the underlying read-only database pool.
func (s *Store) Close() error {
	if s == nil || s.db == nil {
		return nil
	}
	return s.db.Close()
}

// Paths returns the resolved ObeliskPaths associated with this store.
func (s *Store) Paths() ObeliskPaths {
	if s == nil {
		return ObeliskPaths{}
	}
	return s.paths
}

// DriverInfo returns the SQLite driver module name and version.
func (s *Store) DriverInfo() (name, version string) {
	if s == nil {
		return DriverName, DriverVersion
	}
	return s.driverName, s.driverVersion
}

// DB exposes the read-only *sql.DB handle for diagnostics or PRAGMA verification.
func (s *Store) DB() *sql.DB {
	if s == nil {
		return nil
	}
	return s.db
}

// ShrinkMemory asks SQLite to release as much cached memory as possible on a pooled connection.
func (s *Store) ShrinkMemory(ctx context.Context) error {
	if s == nil || s.db == nil {
		return nil
	}
	_, err := s.db.ExecContext(ctx, "PRAGMA shrink_memory")
	return err
}

func resolveOpenPaths(opts OpenOptions) (ObeliskPaths, error) {
	if opts.DBPath == "" {
		return ResolvePaths(opts.PathOptions)
	}
	absDB, err := filepath.Abs(opts.DBPath)
	if err != nil {
		return ObeliskPaths{}, fmt.Errorf("resolve db path: %w", err)
	}
	dataDir := filepath.Dir(absDB)
	base, err := ResolvePaths(opts.PathOptions)
	if err != nil {
		// Still allow explicit DBPath even if home dir or env cannot be resolved.
		return ObeliskPaths{
			Layout:                 LayoutCustom,
			ConfigDir:              dataDir,
			DataDir:                dataDir,
			SettingsPath:           filepath.Join(dataDir, "settings.json"),
			DBPath:                 absDB,
			WriterLockPath:         filepath.Join(dataDir, "writer.lock.sqlite"),
			RecapDir:               filepath.Join(dataDir, "recap"),
			MetadataNeverIndexPath: filepath.Join(dataDir, ".metadata_never_index"),
		}, nil
	}
	base.Layout = LayoutCustom
	base.ConfigDir = dataDir
	base.DataDir = dataDir
	base.SettingsPath = filepath.Join(dataDir, "settings.json")
	base.DBPath = absDB
	base.WriterLockPath = filepath.Join(dataDir, "writer.lock.sqlite")
	base.RecapDir = filepath.Join(dataDir, "recap")
	base.MetadataNeverIndexPath = filepath.Join(dataDir, ".metadata_never_index")
	return base, nil
}

// buildReadOnlyDSN builds a SQLite URI with strict read-only settings and bounded memory pragmas.
func buildReadOnlyDSN(dbPath string) string {
	slashPath := filepath.ToSlash(dbPath)
	escaped := strings.NewReplacer(
		"%", "%25",
		"?", "%3F",
		"#", "%23",
	).Replace(slashPath)
	return fmt.Sprintf(
		"file:%s?mode=ro&_txlock=deferred&_pragma=query_only(1)&_pragma=busy_timeout(%d)&_pragma=cache_size(%d)&_pragma=temp_store(MEMORY)&_pragma=mmap_size(%d)",
		escaped,
		defaultBusyTimeoutMs,
		defaultCacheSizeKB,
		defaultMmapSizeBytes,
	)
}

func (s *Store) introspectSchema(ctx context.Context) error {
	tables, err := s.existingTables(ctx)
	if err != nil {
		return fmt.Errorf("inspect sqlite tables: %w", err)
	}
	s.caps.hasMemoriesTable = tables["memories"]
	s.caps.hasMemoriesFTS = tables["memories_fts"]
	s.caps.hasMessagesFTS = tables["messages_fts"]

	if tables["sessions"] {
		cols, err := s.tableColumns(ctx, "sessions")
		if err != nil {
			return fmt.Errorf("inspect sessions columns: %w", err)
		}
		s.caps.hasSessionStartedBy = cols["started_by"]
	}
	if tables["messages"] {
		cols, err := s.tableColumns(ctx, "messages")
		if err != nil {
			return fmt.Errorf("inspect messages columns: %w", err)
		}
		s.caps.hasMessageHarness = cols["harness_kind"]
	}
	if tables["memories"] {
		cols, err := s.tableColumns(ctx, "memories")
		if err != nil {
			return fmt.Errorf("inspect memories columns: %w", err)
		}
		s.caps.hasMemoryBody = cols["body"]
		s.caps.hasMemoryUpdatedAt = cols["updated_at"]
		s.caps.hasMemoryContentHash = cols["content_hash"]
	}
	return nil
}

func (s *Store) existingTables(ctx context.Context) (map[string]bool, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT name FROM main.sqlite_master WHERE type = 'table'`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	result := make(map[string]bool)
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return nil, err
		}
		result[name] = true
	}
	return result, rows.Err()
}

func (s *Store) tableColumns(ctx context.Context, table string) (map[string]bool, error) {
	// table is strictly an internal allowlisted literal ("sessions", "messages", "memories").
	var query string
	switch table {
	case "sessions":
		query = "PRAGMA table_info(sessions)"
	case "messages":
		query = "PRAGMA table_info(messages)"
	case "memories":
		query = "PRAGMA table_info(memories)"
	default:
		return nil, fmt.Errorf("unsupported table introspection target %q", table)
	}
	rows, err := s.db.QueryContext(ctx, query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	cols := make(map[string]bool)
	for rows.Next() {
		var cid int
		var name, colType string
		var notNull int
		var dflt sql.NullString
		var pk int
		if err := rows.Scan(&cid, &name, &colType, &notNull, &dflt, &pk); err != nil {
			return nil, err
		}
		cols[name] = true
	}
	return cols, rows.Err()
}
