// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
	"github.com/fpcMotif/obelisk/native/mygo/uiapp"
)

func main() {
	launchStart := time.Now()

	fs := flag.NewFlagSet("obelisk-mygo", flag.ExitOnError)
	dbFlag := fs.String("db", "", "path to an existing obelisk.sqlite database")
	homeFlag := fs.String("home", "", "override OBELISK_HOME directory")
	benchStartup := fs.Bool("bench-startup", false, "measure headless cold-start to first-frame latency and heap usage, then exit")
	if err := fs.Parse(os.Args[1:]); err != nil {
		os.Exit(2)
	}

	if *benchStartup {
		if err := runBenchStartup(launchStart, *dbFlag, *homeFlag); err != nil {
			fmt.Fprintf(os.Stderr, "obelisk-mygo --bench-startup: %v\n", err)
			os.Exit(1)
		}
		return
	}

	openOpts, resolvedPaths, resolveErr := buildOpenOptions(*dbFlag, *homeFlag)
	var st *store.Store
	var missingErr string
	if resolveErr != nil {
		missingErr = resolveErr.Error()
	} else {
		opened, err := store.Open(context.Background(), openOpts)
		if err != nil {
			missingErr = err.Error()
		} else {
			st = opened
			resolvedPaths = opened.Paths()
		}
	}

	app := uiapp.NewApp(uiapp.Options{
		Store:         st,
		ResolvedPaths: resolvedPaths,
		DBMissingErr:  missingErr,
		WatchEnabled:  st != nil,
		ObeliskHome:   *homeFlag,
	})

	mygo.App.SetName("Obelisk")
	mygo.App.WhenReady(func() {
		mygo.NewWindow(mygo.WindowOptions{
			Title:           "Obelisk",
			Width:           1280,
			Height:          820,
			MinWidth:        840,
			MinHeight:       560,
			BackgroundColor: "#0a0b14",
			StateKey:        "obelisk-main",
			Content:         ui.View(app.View),
		})
	})
	mygo.App.OnQuit(func() {
		app.Close()
		if st != nil {
			_ = st.Close()
		}
	})

	if err := mygo.App.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "obelisk-mygo: %v\n", err)
		os.Exit(1)
	}
}

func buildOpenOptions(dbPath, homeOverride string) (store.OpenOptions, store.ObeliskPaths, error) {
	pathOpts := store.PathOptions{}
	if strings.TrimSpace(homeOverride) != "" {
		override := strings.TrimSpace(homeOverride)
		pathOpts.LookupEnv = func(key string) (string, bool) {
			if key == "OBELISK_HOME" {
				return override, true
			}
			return os.LookupEnv(key)
		}
	}

	opts := store.OpenOptions{
		DBPath:      strings.TrimSpace(dbPath),
		PathOptions: pathOpts,
	}

	if opts.DBPath != "" {
		absDB, err := filepath.Abs(opts.DBPath)
		if err != nil {
			return opts, store.ObeliskPaths{}, err
		}
		dataDir := filepath.Dir(absDB)
		return opts, store.ObeliskPaths{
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

	paths, err := store.ResolvePaths(pathOpts)
	return opts, paths, err
}

func runBenchStartup(launchStart time.Time, dbPath, homeOverride string) error {
	openOpts, _, resolveErr := buildOpenOptions(dbPath, homeOverride)

	var st *store.Store
	var err error
	sourceLabel := "configured"
	var tempDir string

	if resolveErr == nil {
		st, err = store.Open(context.Background(), openOpts)
	} else {
		err = resolveErr
	}

	if err != nil {
		if dbPath != "" && !errors.Is(err, store.ErrDBNotFound) {
			return err
		}
		// Seed an ephemeral fixture database so startup benchmarking works on fresh hosts.
		tempDir, err = os.MkdirTemp("", "obelisk-mygo-bench-*")
		if err != nil {
			return fmt.Errorf("create temp dir for startup bench: %w", err)
		}
		defer func() { _ = os.RemoveAll(tempDir) }()

		fix, seedErr := testutil.SeedFixtureAt(tempDir, testutil.FixtureOptions{
			ExtendedMemorySchema: true,
			CheckpointAndClose:   true,
		})
		if seedErr != nil {
			return fmt.Errorf("seed ephemeral db: %w", seedErr)
		}

		// Reset cold-start timer after fixture seeding so we measure actual app startup.
		launchStart = time.Now()
		sourceLabel = "ephemeral-fixture"
		st, err = store.Open(context.Background(), store.OpenOptions{DBPath: fix.DBPath})
		if err != nil {
			return fmt.Errorf("open ephemeral db: %w", err)
		}
	}
	defer func() { _ = st.Close() }()

	mountStart := time.Now()
	app := uiapp.NewApp(uiapp.Options{
		Store:         st,
		ResolvedPaths: st.Paths(),
		WatchEnabled:  false,
	})
	defer app.Close()

	tt := ui.NewTester(app.View, 1280, 820)
	defer tt.Close()

	firstFrameDur := time.Since(mountStart)
	totalDur := time.Since(launchStart)

	if u := tt.Untracked(); len(u) > 0 {
		return fmt.Errorf("untracked reads detected during startup: %v", u)
	}
	if w := tt.OwnedWrites(); len(w) > 0 {
		return fmt.Errorf("owned writes detected during startup: %v", w)
	}
	if se := tt.StaticEffects(); len(se) > 0 {
		return fmt.Errorf("static effects detected during startup: %v", se)
	}
	if dm := tt.DisposedMemos(); len(dm) > 0 {
		return fmt.Errorf("disposed memos detected during startup: %v", dm)
	}
	if tt.Animating() || tt.FrameRequested() {
		return fmt.Errorf("app not idle at rest (animating=%v frame_requested=%v)", tt.Animating(), tt.FrameRequested())
	}

	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	heapAllocMB := float64(mem.HeapAlloc) / (1024 * 1024)
	heapSysMB := float64(mem.HeapSys) / (1024 * 1024)
	stats := tt.Stats()

	fmt.Printf(
		"obelisk-mygo bench-startup (%s): launch_to_first_frame=%.2fms ui_first_frame=%.2fms heap_alloc=%.2fMB heap_sys=%.2fMB nodes_made=%d bindings=%d sessions=%d\n",
		sourceLabel,
		float64(totalDur.Microseconds())/1000.0,
		float64(firstFrameDur.Microseconds())/1000.0,
		heapAllocMB,
		heapSysMB,
		stats.Made,
		stats.Bindings,
		len(app.Sessions.Peek()),
	)
	return nil
}
