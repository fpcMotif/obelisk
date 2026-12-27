// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"

	tea "charm.land/bubbletea/v2"

	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/tui"
)

// Version may be overridden at link time via -ldflags "-X main.Version=...".
var Version = "0.1.0-dev"

type cliConfig struct {
	dbPath      string
	obeliskHome string
	showVersion bool
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	cfg, helpShown, err := parseFlags(args, stderr)
	if err != nil {
		return 2
	}
	if helpShown {
		return 0
	}
	if cfg.showVersion {
		_, _ = fmt.Fprintf(stdout, "obelisk-tui %s (%s %s)\n", Version, store.DriverName, store.DriverVersion)
		return 0
	}

	ctx := context.Background()
	openOpts := buildOpenOptions(cfg)

	var (
		storesMu sync.Mutex
		stores   []*store.Store
	)
	trackStore := func(s *store.Store) {
		if s == nil {
			return
		}
		storesMu.Lock()
		stores = append(stores, s)
		storesMu.Unlock()
	}
	closeStores := func() {
		storesMu.Lock()
		defer storesMu.Unlock()
		for _, s := range stores {
			_ = s.Close()
		}
		stores = nil
	}

	st, openErr := store.Open(ctx, openOpts)
	if openErr != nil && !errors.Is(openErr, store.ErrDBNotFound) {
		_, _ = fmt.Fprintf(stderr, "obelisk-tui: failed to open database: %v\n", openErr)
		return 1
	}
	trackStore(st)

	var resolvedPaths store.ObeliskPaths
	if st != nil {
		resolvedPaths = st.Paths()
	} else {
		p, err := resolveMissingDBPaths(cfg, openOpts.PathOptions)
		if err != nil {
			_, _ = fmt.Fprintf(stderr, "obelisk-tui: failed to resolve Obelisk paths: %v\n", err)
			return 1
		}
		resolvedPaths = p
	}

	model := tui.New(tui.Options{
		Store:        st,
		Paths:        resolvedPaths,
		MissingDBErr: openErr,
		Version:      Version,
		OpenStore: func(openCtx context.Context) (*store.Store, error) {
			opened, err := store.Open(openCtx, openOpts)
			if err != nil {
				return nil, err
			}
			trackStore(opened)
			return opened, nil
		},
	})

	// Always stop the WAL watcher BEFORE closing SQLite handles so zero goroutines leak.
	defer func() {
		_ = model.Close()
		closeStores()
	}()

	prog := tea.NewProgram(model)
	if _, err := prog.Run(); err != nil {
		_, _ = fmt.Fprintf(stderr, "obelisk-tui: runtime error: %v\n", err)
		return 1
	}
	return 0
}

func parseFlags(args []string, stderr io.Writer) (cliConfig, bool, error) {
	var cfg cliConfig
	fs := flag.NewFlagSet("obelisk-tui", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.StringVar(&cfg.dbPath, "db", "", "Explicit path to obelisk.sqlite (opened strictly read-only)")
	fs.StringVar(&cfg.obeliskHome, "home", "", "Override OBELISK_HOME data/config directory")
	fs.BoolVar(&cfg.showVersion, "version", false, "Print version information and exit")
	fs.Usage = func() {
		_, _ = fmt.Fprintf(stderr, "Obelisk TUI — calm, exact, auditable terminal viewer for local agent history\n\nUsage:\n  obelisk-tui [flags]\n\nFlags:\n  --db string\n        Explicit path to obelisk.sqlite (opened strictly read-only)\n  --home string\n        Override OBELISK_HOME data/config directory\n  --version\n        Print version information and exit\n")
	}
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return cfg, true, nil
		}
		return cfg, false, err
	}
	return cfg, false, nil
}

func buildOpenOptions(cfg cliConfig) store.OpenOptions {
	opts := store.OpenOptions{
		DBPath: strings.TrimSpace(cfg.dbPath),
	}
	if home := strings.TrimSpace(cfg.obeliskHome); home != "" {
		opts.PathOptions.LookupEnv = func(key string) (string, bool) {
			if key == "OBELISK_HOME" {
				return home, true
			}
			return os.LookupEnv(key)
		}
	}
	return opts
}

func resolveMissingDBPaths(cfg cliConfig, pathOpts store.PathOptions) (store.ObeliskPaths, error) {
	if db := strings.TrimSpace(cfg.dbPath); db != "" {
		absDB, err := filepath.Abs(db)
		if err != nil {
			return store.ObeliskPaths{}, err
		}
		dataDir := filepath.Dir(absDB)
		return store.ObeliskPaths{
			Layout:                 store.LayoutCustom,
			ConfigDir:              dataDir,
			DataDir:                dataDir,
			SettingsPath:           filepath.Join(dataDir, "settings.json"),
			DBPath:                 absDB,
			WriterLockPath:         filepath.Join(dataDir, "writer.lock.sqlite"),
			RecapDir:               filepath.Join(dataDir, "recap"),
			MetadataNeverIndexPath: filepath.Join(dataDir, ".metadata_never_index"),
		}, nil
	}
	return store.ResolvePaths(pathOpts)
}
