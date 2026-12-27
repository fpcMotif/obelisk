// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package main

import (
	"bytes"
	"path/filepath"
	"strings"
	"testing"

	"github.com/fpcMotif/obelisk/native/mygo/store"
)

func TestCLIModFlagsVersionAndHelp(t *testing.T) {
	var stdout, stderr bytes.Buffer
	code := run([]string{"--version"}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("expected exit code 0 for --version, got %d (stderr=%q)", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "obelisk-tui") || !strings.Contains(stdout.String(), store.DriverName) {
		t.Errorf("unexpected --version output: %q", stdout.String())
	}

	stdout.Reset()
	stderr.Reset()
	code = run([]string{"--help"}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("expected exit code 0 for --help, got %d", code)
	}
	if !strings.Contains(stderr.String(), "--db") || !strings.Contains(stderr.String(), "--home") {
		t.Errorf("expected --db and --home in usage output, got: %q", stderr.String())
	}

	stdout.Reset()
	stderr.Reset()
	code = run([]string{"--unknown-flag"}, &stdout, &stderr)
	if code != 2 {
		t.Fatalf("expected exit code 2 for unknown flag, got %d", code)
	}
}

func TestCLIInvalidRelativeHomeExitsNonZero(t *testing.T) {
	var stdout, stderr bytes.Buffer
	code := run([]string{"--home", "relative/path/not/allowed"}, &stdout, &stderr)
	if code == 0 {
		t.Fatal("expected non-zero exit code for relative --home")
	}
	if !strings.Contains(stderr.String(), "OBELISK_HOME") {
		t.Errorf("expected clear OBELISK_HOME error on stderr, got %q", stderr.String())
	}
}

func TestResolveMissingDBPaths(t *testing.T) {
	dir := t.TempDir()
	explicitDB := filepath.Join(dir, "custom.sqlite")
	p, err := resolveMissingDBPaths(cliConfig{dbPath: explicitDB}, store.PathOptions{})
	if err != nil {
		t.Fatalf("resolveMissingDBPaths: %v", err)
	}
	if p.DBPath != explicitDB || p.DataDir != dir || p.Layout != store.LayoutCustom {
		t.Fatalf("unexpected resolved missing DB paths: %+v", p)
	}
}
