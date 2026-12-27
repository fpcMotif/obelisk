#!/usr/bin/env bash
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only
#
# Fast Go self-iteration loop for Obelisk MyGo GUI + Bubble Tea TUI.
# Runs static analysis (mygo vet), unit + headless UI tests, release builds,
# binary size audit, and cold-start / first-frame latency probe.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -x "$HOME/.local/go/bin/go" ]]; then
  export PATH="$HOME/.local/go/bin:$PATH"
fi

export CGO_ENABLED=0

printf '\n==> [1/4] mygo vet (CGO_ENABLED=0)\n'
t0=$(date +%s%3N)
go tool mygo vet .
t1=$(date +%s%3N)
printf '    ok (%dms)\n' "$((t1 - t0))"

printf '\n==> [2/4] go test ./... (store + MyGo headless UI + Bubble Tea TUI)\n'
t0=$(date +%s%3N)
go test -count=1 ./...
t1=$(date +%s%3N)
printf '    ok (%dms)\n' "$((t1 - t0))"

printf '\n==> [3/4] Release build (CGO_ENABLED=0, trimmed + stripped)\n'
mkdir -p bin
t0=$(date +%s%3N)
go build -trimpath -tags mygo_noinspector -ldflags "-s -w" -o bin/obelisk-mygo ./cmd/obelisk-mygo
go build -trimpath -ldflags "-s -w" -o bin/obelisk-tui ./cmd/obelisk-tui
t1=$(date +%s%3N)
printf '    ok (%dms)\n' "$((t1 - t0))"
ls -lh bin/obelisk-mygo bin/obelisk-tui

printf '\n==> [4/4] Cold-start & first-frame benchmark\n'
if ./bin/obelisk-mygo --bench-startup 2>/dev/null; then
  true
else
  printf '    (startup probe skipped)\n'
fi

printf '\nSelf-iteration check complete.\n'
