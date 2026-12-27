// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//go:build ignore

// Command seed-fixture populates a realistic Stage 1 Obelisk SQLite database
// (WAL mode, multi-provider sessions, FTS5 indexes, diffs, subagents, workflows,
// and sync-ready memories) into a target directory for live E2E & benchmark runs.
package main

import (
	"fmt"
	"os"

	"github.com/fpcMotif/obelisk/native/mygo/store/testutil"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintf(os.Stderr, "usage: go run scripts/seed-fixture.go <dir>\n")
		os.Exit(2)
	}
	fix, err := testutil.SeedFixtureAt(os.Args[1], testutil.FixtureOptions{
		ExtendedMemorySchema: true,
		CheckpointAndClose:   true,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "seed-fixture: %v\n", err)
		os.Exit(1)
	}
	fmt.Println(fix.DBPath)
}
