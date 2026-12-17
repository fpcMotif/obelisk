// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// StorageLayout identifies which storage layout Obelisk resolved.
type StorageLayout string

const (
	LayoutCustom StorageLayout = "custom"
	LayoutLegacy StorageLayout = "legacy"
	LayoutXDG    StorageLayout = "xdg"
)

// ErrRelativeObeliskHome is returned when OBELISK_HOME is neither absolute nor ~-prefixed.
var ErrRelativeObeliskHome = errors.New("OBELISK_HOME must be an absolute path or begin with ~")

// ObeliskPaths holds all resolved Obelisk storage paths.
type ObeliskPaths struct {
	Layout                 StorageLayout `json:"layout"`
	ConfigDir              string        `json:"config_dir"`
	DataDir                string        `json:"data_dir"`
	SettingsPath           string        `json:"settings_path"`
	DBPath                 string        `json:"db_path"`
	WriterLockPath         string        `json:"writer_lock_path"`
	RecapDir               string        `json:"recap_dir"`
	LegacyDir              string        `json:"legacy_dir"`
	LegacyDBPath           string        `json:"legacy_db_path"`
	MetadataNeverIndexPath string        `json:"metadata_never_index_path"`
}

// PathOptions configures ResolvePaths for production or deterministic tests.
type PathOptions struct {
	// Env overrides process environment lookup when non-nil.
	// An empty non-nil map isolates resolution from host environment variables.
	Env map[string]string
	// LookupEnv overrides environment lookup if non-nil (takes precedence over Env).
	LookupEnv func(key string) (string, bool)
	// HomeDir overrides os.UserHomeDir when non-empty.
	HomeDir string
	// PathExists overrides filesystem existence checks when non-nil.
	PathExists func(path string) bool
}

// ResolvePaths resolves Obelisk's config and data paths following
// packages/core/src/paths.ts precedence exactly:
//  1. OBELISK_HOME (absolute or ~/...; error if relative) -> custom
//  2. Existing ~/.obelisk directory -> legacy
//  3. OBELISK_USE_XDG == "1" -> xdg (ignoring relative XDG_* env vars)
//  4. Default fallback -> legacy
func ResolvePaths(opts PathOptions) (ObeliskPaths, error) {
	homeDir := opts.HomeDir
	if homeDir == "" {
		var err error
		homeDir, err = os.UserHomeDir()
		if err != nil {
			return ObeliskPaths{}, fmt.Errorf("resolve user home directory: %w", err)
		}
	}
	home, err := filepath.Abs(homeDir)
	if err != nil {
		return ObeliskPaths{}, fmt.Errorf("resolve absolute home directory: %w", err)
	}

	lookupEnv := opts.LookupEnv
	if lookupEnv == nil {
		if opts.Env != nil {
			lookupEnv = func(key string) (string, bool) {
				v, ok := opts.Env[key]
				return v, ok
			}
		} else {
			lookupEnv = os.LookupEnv
		}
	}

	pathExists := opts.PathExists
	if pathExists == nil {
		pathExists = defaultPathExists
	}

	getEnv := func(key string) string {
		v, _ := lookupEnv(key)
		return v
	}

	legacyDir := filepath.Join(home, ".obelisk")
	legacyDBPath := filepath.Join(home, ".claude", "obelisk.sqlite")

	configuredHome, err := absoluteEnvPath(getEnv("OBELISK_HOME"), home, "OBELISK_HOME", true)
	if err != nil {
		return ObeliskPaths{}, err
	}

	var layout StorageLayout
	var configDir string
	var dataDir string

	switch {
	case configuredHome != "":
		layout = LayoutCustom
		configDir = configuredHome
		dataDir = configuredHome
	case pathExists(legacyDir):
		layout = LayoutLegacy
		configDir = legacyDir
		dataDir = legacyDir
	case getEnv("OBELISK_USE_XDG") == "1":
		layout = LayoutXDG
		xdgConfigBase, _ := absoluteEnvPath(getEnv("XDG_CONFIG_HOME"), home, "XDG_CONFIG_HOME", false)
		if xdgConfigBase == "" {
			xdgConfigBase = filepath.Join(home, ".config")
		}
		xdgDataBase, _ := absoluteEnvPath(getEnv("XDG_DATA_HOME"), home, "XDG_DATA_HOME", false)
		if xdgDataBase == "" {
			xdgDataBase = filepath.Join(home, ".local", "share")
		}
		configDir = filepath.Join(xdgConfigBase, "obelisk")
		dataDir = filepath.Join(xdgDataBase, "obelisk")
	default:
		layout = LayoutLegacy
		configDir = legacyDir
		dataDir = legacyDir
	}

	return ObeliskPaths{
		Layout:                 layout,
		ConfigDir:              configDir,
		DataDir:                dataDir,
		SettingsPath:           filepath.Join(configDir, "settings.json"),
		DBPath:                 filepath.Join(dataDir, "obelisk.sqlite"),
		WriterLockPath:         filepath.Join(dataDir, "writer.lock.sqlite"),
		RecapDir:               filepath.Join(dataDir, "recap"),
		LegacyDir:              legacyDir,
		LegacyDBPath:           legacyDBPath,
		MetadataNeverIndexPath: filepath.Join(dataDir, ".metadata_never_index"),
	}, nil
}

func expandTilde(value, homeDir string) string {
	if value == "~" {
		return homeDir
	}
	if strings.HasPrefix(value, "~/") || strings.HasPrefix(value, "~\\") {
		return filepath.Join(homeDir, value[2:])
	}
	return value
}

func absoluteEnvPath(value, homeDir, name string, expandHome bool) (string, error) {
	if strings.TrimSpace(value) == "" {
		return "", nil
	}
	expanded := value
	if expandHome {
		expanded = expandTilde(value, homeDir)
	}
	if !filepath.IsAbs(expanded) {
		if name == "OBELISK_HOME" {
			return "", ErrRelativeObeliskHome
		}
		return "", nil
	}
	return filepath.Clean(expanded), nil
}

func defaultPathExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}
