// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package main

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/fpcMotif/obelisk/native/mygo/store"
	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
)

func TestBuildOpenOptionsDBAndHome(t *testing.T) {
	dir := t.TempDir()
	explicitDB := filepath.Join(dir, "custom.sqlite")

	opts, paths, err := buildOpenOptions(explicitDB, "")
	if err != nil {
		t.Fatalf("buildOpenOptions(--db): %v", err)
	}
	if opts.DBPath != explicitDB {
		t.Errorf("opts.DBPath = %q, want %q", opts.DBPath, explicitDB)
	}
	if paths.Layout != store.LayoutCustom || paths.DBPath != explicitDB {
		t.Errorf("paths = %+v, want custom layout at %q", paths, explicitDB)
	}

	homeDir := filepath.Join(dir, "obelisk-home")
	_, homePaths, err := buildOpenOptions("", homeDir)
	if err != nil {
		t.Fatalf("buildOpenOptions(--home): %v", err)
	}
	wantHomeDB := filepath.Join(homeDir, "obelisk.sqlite")
	if homePaths.Layout != store.LayoutCustom || homePaths.DBPath != wantHomeDB {
		t.Errorf("homePaths = %+v, want custom layout at %q", homePaths, wantHomeDB)
	}
}

func TestRunBenchStartupConfiguredAndEphemeral(t *testing.T) {
	fix := testutil.SeedFixtureDB(t, testutil.FixtureOptions{
		ExtendedMemorySchema: true,
		CheckpointAndClose:   true,
	})

	if err := runBenchStartup(time.Now(), fix.DBPath, ""); err != nil {
		t.Fatalf("runBenchStartup configured db: %v", err)
	}

	missingHome := filepath.Join(t.TempDir(), "nonexistent-home")
	if err := runBenchStartup(time.Now(), "", missingHome); err != nil {
		t.Fatalf("runBenchStartup ephemeral fallback: %v", err)
	}
}
