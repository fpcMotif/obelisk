// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store_test

import (
	"errors"
	"path/filepath"
	"testing"

	"github.com/fpcMotif/obelisk/native/mygo/store"
)

func TestResolvePaths_ObeliskHomeAbsoluteAndTilde(t *testing.T) {
	home := filepath.Join(t.TempDir(), "home")

	t.Run("absolute OBELISK_HOME wins over legacy and XDG", func(t *testing.T) {
		custom := filepath.Join(home, "custom-obelisk")
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir: home,
			Env: map[string]string{
				"OBELISK_HOME":    custom,
				"OBELISK_USE_XDG": "1",
			},
			PathExists: func(string) bool { return true },
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutCustom {
			t.Fatalf("Layout = %q, want %q", got.Layout, store.LayoutCustom)
		}
		if got.ConfigDir != custom || got.DataDir != custom {
			t.Fatalf("ConfigDir/DataDir = %q / %q, want %q", got.ConfigDir, got.DataDir, custom)
		}
		if got.DBPath != filepath.Join(custom, "obelisk.sqlite") {
			t.Fatalf("DBPath = %q", got.DBPath)
		}
		if got.WriterLockPath != filepath.Join(custom, "writer.lock.sqlite") {
			t.Fatalf("WriterLockPath = %q", got.WriterLockPath)
		}
		if got.MetadataNeverIndexPath != filepath.Join(custom, ".metadata_never_index") {
			t.Fatalf("MetadataNeverIndexPath = %q", got.MetadataNeverIndexPath)
		}
		if got.SettingsPath != filepath.Join(custom, "settings.json") {
			t.Fatalf("SettingsPath = %q", got.SettingsPath)
		}
		if got.RecapDir != filepath.Join(custom, "recap") {
			t.Fatalf("RecapDir = %q", got.RecapDir)
		}
		if got.LegacyDir != filepath.Join(home, ".obelisk") {
			t.Fatalf("LegacyDir = %q", got.LegacyDir)
		}
		if got.LegacyDBPath != filepath.Join(home, ".claude", "obelisk.sqlite") {
			t.Fatalf("LegacyDBPath = %q", got.LegacyDBPath)
		}
	})

	t.Run("tilde exact expands to home", func(t *testing.T) {
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir: home,
			Env:     map[string]string{"OBELISK_HOME": "~"},
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutCustom || got.DataDir != home {
			t.Fatalf("got layout=%q dataDir=%q, want custom / %q", got.Layout, got.DataDir, home)
		}
	})

	t.Run("tilde slash expands under home", func(t *testing.T) {
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir: home,
			Env:     map[string]string{"OBELISK_HOME": "~/data/obelisk-custom"},
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		want := filepath.Join(home, "data", "obelisk-custom")
		if got.Layout != store.LayoutCustom || got.DataDir != want {
			t.Fatalf("got layout=%q dataDir=%q, want custom / %q", got.Layout, got.DataDir, want)
		}
	})

	t.Run("relative OBELISK_HOME returns error", func(t *testing.T) {
		for _, bad := range []string{"./obelisk", "relative/dir", "~other/dir"} {
			_, err := store.ResolvePaths(store.PathOptions{
				HomeDir: home,
				Env:     map[string]string{"OBELISK_HOME": bad},
			})
			if !errors.Is(err, store.ErrRelativeObeliskHome) {
				t.Fatalf("OBELISK_HOME=%q: err = %v, want ErrRelativeObeliskHome", bad, err)
			}
		}
	})
}

func TestResolvePaths_LegacyAndXDGPrecedence(t *testing.T) {
	home := filepath.Join(t.TempDir(), "home")
	legacyDir := filepath.Join(home, ".obelisk")

	t.Run("existing ~/.obelisk chooses legacy even when OBELISK_USE_XDG=1", func(t *testing.T) {
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir: home,
			Env: map[string]string{
				"OBELISK_USE_XDG": "1",
				"XDG_CONFIG_HOME": filepath.Join(home, "cfg"),
				"XDG_DATA_HOME":   filepath.Join(home, "dat"),
			},
			PathExists: func(p string) bool { return p == legacyDir },
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutLegacy {
			t.Fatalf("Layout = %q, want legacy", got.Layout)
		}
		if got.DataDir != legacyDir || got.ConfigDir != legacyDir {
			t.Fatalf("ConfigDir/DataDir = %q / %q, want %q", got.ConfigDir, got.DataDir, legacyDir)
		}
	})

	t.Run("OBELISK_USE_XDG=1 with defaults when ~/.obelisk absent", func(t *testing.T) {
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir:    home,
			Env:        map[string]string{"OBELISK_USE_XDG": "1"},
			PathExists: func(string) bool { return false },
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutXDG {
			t.Fatalf("Layout = %q, want xdg", got.Layout)
		}
		wantCfg := filepath.Join(home, ".config", "obelisk")
		wantData := filepath.Join(home, ".local", "share", "obelisk")
		if got.ConfigDir != wantCfg {
			t.Fatalf("ConfigDir = %q, want %q", got.ConfigDir, wantCfg)
		}
		if got.DataDir != wantData {
			t.Fatalf("DataDir = %q, want %q", got.DataDir, wantData)
		}
		if got.MetadataNeverIndexPath != filepath.Join(wantData, ".metadata_never_index") {
			t.Fatalf("MetadataNeverIndexPath = %q", got.MetadataNeverIndexPath)
		}
	})

	t.Run("OBELISK_USE_XDG=1 uses absolute XDG dirs and ignores relative XDG vars", func(t *testing.T) {
		absCfg := filepath.Join(home, "my-cfg")
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir: home,
			Env: map[string]string{
				"OBELISK_USE_XDG": "1",
				"XDG_CONFIG_HOME": absCfg,
				"XDG_DATA_HOME":   "relative/data",
			},
			PathExists: func(string) bool { return false },
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutXDG {
			t.Fatalf("Layout = %q, want xdg", got.Layout)
		}
		if got.ConfigDir != filepath.Join(absCfg, "obelisk") {
			t.Fatalf("ConfigDir = %q, want %q", got.ConfigDir, filepath.Join(absCfg, "obelisk"))
		}
		wantData := filepath.Join(home, ".local", "share", "obelisk")
		if got.DataDir != wantData {
			t.Fatalf("DataDir = %q, want fallback %q", got.DataDir, wantData)
		}
	})

	t.Run("default fallback is legacy when nothing set", func(t *testing.T) {
		got, err := store.ResolvePaths(store.PathOptions{
			HomeDir:    home,
			Env:        map[string]string{},
			PathExists: func(string) bool { return false },
		})
		if err != nil {
			t.Fatalf("ResolvePaths() error = %v", err)
		}
		if got.Layout != store.LayoutLegacy || got.DataDir != legacyDir {
			t.Fatalf("got layout=%q dataDir=%q, want legacy / %q", got.Layout, got.DataDir, legacyDir)
		}
	})
}
