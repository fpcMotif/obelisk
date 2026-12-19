// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const metadataNeverIndexName = ".metadata_never_index"

// RevealOptions configures RevealPathWithOptions (primarily for testing).
type RevealOptions struct {
	GOOS   string
	Runner CommandRunner
}

// SettingsStatus inspects the store's resolved paths, on-disk artifacts,
// Spotlight exclusion marker, and SQLite runtime configuration.
func (s *Store) SettingsStatus(ctx context.Context) SettingsStatus {
	paths := s.Paths()
	driverName, driverVersion := s.DriverInfo()

	status := SettingsStatus{
		Paths:         paths,
		DriverName:    driverName,
		DriverVersion: driverVersion,
		ReadOnly:      true,
	}

	if fi, err := os.Stat(paths.DBPath); err == nil {
		status.DBExists = true
		status.DBSizeBytes = fi.Size()
	}
	if fi, err := os.Stat(paths.DBPath + "-wal"); err == nil {
		status.WALExists = true
		status.WALSizeBytes = fi.Size()
	}
	if _, err := os.Stat(paths.DBPath + "-shm"); err == nil {
		status.SHMExists = true
	}
	if _, err := os.Stat(paths.WriterLockPath); err == nil {
		status.WriterLockExists = true
	}
	if _, err := os.Stat(paths.MetadataNeverIndexPath); err == nil {
		status.MetadataNeverIndexPresent = true
	}

	if s != nil && s.db != nil && ctx.Err() == nil {
		var journalMode string
		if err := s.db.QueryRowContext(ctx, "PRAGMA journal_mode").Scan(&journalMode); err == nil {
			status.JournalMode = journalMode
		}
		var sqliteVer string
		if err := s.db.QueryRowContext(ctx, "SELECT sqlite_version()").Scan(&sqliteVer); err == nil {
			status.SQLiteVersion = sqliteVer
		}
	}

	return status
}

// EnsureMetadataNeverIndex atomically ensures `<dataDir>/.metadata_never_index` exists
// (preventing macOS Spotlight indexing of Obelisk data files).
// Returns created=true if the marker file was newly created, false if it already existed.
func EnsureMetadataNeverIndex(dataDir string) (created bool, err error) {
	if strings.TrimSpace(dataDir) == "" {
		return false, errors.New("dataDir must not be empty")
	}
	if err := os.MkdirAll(dataDir, 0o755); err != nil {
		return false, fmt.Errorf("create data directory %s: %w", dataDir, err)
	}
	target := filepath.Join(dataDir, metadataNeverIndexName)
	f, err := os.OpenFile(target, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
	if err != nil {
		if errors.Is(err, os.ErrExist) {
			return false, nil
		}
		return false, fmt.Errorf("create %s: %w", target, err)
	}
	if closeErr := f.Close(); closeErr != nil {
		return true, closeErr
	}
	return true, nil
}

// RemoveMetadataNeverIndex removes `<dataDir>/.metadata_never_index` if present.
func RemoveMetadataNeverIndex(dataDir string) error {
	if strings.TrimSpace(dataDir) == "" {
		return errors.New("dataDir must not be empty")
	}
	target := filepath.Join(dataDir, metadataNeverIndexName)
	err := os.Remove(target)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// RevealPath reveals an existing filesystem path in the platform file manager
// without ever executing the target file:
//   - macOS: `open -R -- <absPath>` (selects item in Finder without launching it)
//   - Linux: `xdg-open <parentDir>` (opens containing folder when path is a file)
//   - Windows: `explorer.exe /select,<absPath>`
func RevealPath(path string) error {
	return RevealPathWithOptions(context.Background(), path, RevealOptions{})
}

// RevealPathWithOptions reveals path using optional OS/runner overrides for testing.
func RevealPathWithOptions(ctx context.Context, path string, opts RevealOptions) error {
	if strings.TrimSpace(path) == "" {
		return errors.New("reveal path must not be empty")
	}
	absPath, err := filepath.Abs(path)
	if err != nil {
		return fmt.Errorf("resolve reveal path %q: %w", path, err)
	}
	fi, err := os.Stat(absPath)
	if err != nil {
		return fmt.Errorf("stat reveal path %q: %w", absPath, err)
	}

	targetOS := opts.GOOS
	if targetOS == "" {
		targetOS = runtime.GOOS
	}
	runner := opts.Runner
	if runner == nil {
		runner = defaultCommandRunner{}
	}

	var spec CommandSpec
	switch targetOS {
	case "darwin":
		spec = CommandSpec{
			Name: "open",
			Args: []string{"-R", "--", absPath},
		}
	case "linux":
		targetDir := absPath
		if !fi.IsDir() {
			targetDir = filepath.Dir(absPath)
		}
		spec = CommandSpec{
			Name: "xdg-open",
			Args: []string{targetDir},
		}
	case "windows":
		spec = CommandSpec{
			Name: "explorer.exe",
			Args: []string{"/select," + absPath},
		}
	default:
		return fmt.Errorf("reveal path unsupported on %s", targetOS)
	}

	_, err = runner.Run(ctx, spec)
	return err
}

// TriggerBuild invokes `obelisk --build` safely (without a shell) and forwards
// the caller's environment plus optional OBELISK_HOME override.
func TriggerBuild(ctx context.Context, opts BuildOptions) (BuildResult, error) {
	binary := strings.TrimSpace(opts.Binary)
	if binary == "" {
		binary = "obelisk"
	}
	args := opts.Args
	if len(args) == 0 {
		args = []string{"--build"}
	} else {
		args = append([]string(nil), args...)
	}

	env := buildForwardEnv(opts.Env, opts.ObeliskHome)

	runCtx := ctx
	var cancel context.CancelFunc
	if opts.Timeout > 0 {
		runCtx, cancel = context.WithTimeout(ctx, opts.Timeout)
		defer cancel()
	}

	runner := opts.Runner
	if runner == nil {
		runner = defaultCommandRunner{}
	}

	started := time.Now()
	out, err := runner.Run(runCtx, CommandSpec{
		Name: binary,
		Args: args,
		Dir:  opts.WorkDir,
		Env:  env,
	})
	elapsed := time.Since(started)

	res := BuildResult{
		Command:  binary,
		Args:     args,
		Stdout:   out.Stdout,
		Stderr:   out.Stderr,
		ExitCode: out.ExitCode,
		Duration: elapsed,
	}
	return res, err
}

func buildForwardEnv(base []string, obeliskHome string) []string {
	var env []string
	if base != nil {
		env = append([]string(nil), base...)
	} else {
		env = os.Environ()
	}
	if obeliskHome == "" {
		return env
	}

	replaced := false
	for i, kv := range env {
		if strings.HasPrefix(kv, "OBELISK_HOME=") {
			env[i] = "OBELISK_HOME=" + obeliskHome
			replaced = true
		}
	}
	if !replaced {
		env = append(env, "OBELISK_HOME="+obeliskHome)
	}
	return env
}

type defaultCommandRunner struct{}

func (defaultCommandRunner) Run(ctx context.Context, spec CommandSpec) (CommandOutput, error) {
	cmd := exec.CommandContext(ctx, spec.Name, spec.Args...)
	if spec.Dir != "" {
		cmd.Dir = spec.Dir
	}
	if spec.Env != nil {
		cmd.Env = spec.Env
	}
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr

	err := cmd.Run()
	exitCode := 0
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			exitCode = exitErr.ExitCode()
		} else {
			exitCode = -1
		}
	}
	return CommandOutput{
		Stdout:   stdout.String(),
		Stderr:   stderr.String(),
		ExitCode: exitCode,
	}, err
}
