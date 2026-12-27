<!-- Copyright (C) 2026 tommy0103 and contributors. -->
<!-- SPDX-License-Identifier: AGPL-3.0-only -->

# Obelisk Native Go Viewers (MyGo GUI + Bubble Tea TUI)

Thin, `CGO_ENABLED=0`, Stage 1 macOS-first native viewers for Obelisk sharing one UI-free pure-Go SQLite store package:

- **`obelisk-mygo`** — GPU-rendered native desktop GUI built with [`github.com/egoist/mygo`](https://github.com/egoist/mygo) (`v1.0.0-beta.13`)
- **`obelisk-tui`** — Terminal UI built with Charmbracelet Bubble Tea v2 (`charm.land/bubbletea/v2`), Lip Gloss v2, and Bubbles v2
- **`store/`** — UI-free pure-Go database, paths, ADR-0007 session-detail projection, FTS5 search, sync-ready memories, WAL watcher, and settings actions backed by [`github.com/liustack/sqlite`](https://github.com/liustack/sqlite) (`v0.10.0`, SQLite 3.54.1 with FTS5 compiled to Go assembly)

## Design Principles

1. **Strictly `CGO_ENABLED=0`**: Zero cgo wrappers; cross-compiles cleanly to macOS (`darwin/arm64`, `darwin/amd64`) and Linux (`linux/amd64`) from any host in ~1–2 seconds.
2. **Read-only WAL compatibility**: Reads existing `~/.obelisk/obelisk.sqlite` (respecting `OBELISK_HOME`, `OBELISK_USE_XDG=1`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME` matching `packages/core/src/paths.ts`) with `mode=ro`, `query_only=1`, `busy_timeout=250`, bounded `cache_size=-16000`, `temp_store=MEMORY`, `mmap_size=67108864`, and a low-memory connection pool (`MaxOpenConns=4`, `MaxIdleConns=1`, `ConnMaxIdleTime=15s`). Never opens or locks `writer.lock.sqlite` and never breaks daemon arbitration.
3. **ADR-0007 provider-agnostic seam**: All canonical session-detail projection (`store/assemble.go`) and tool/diff formatting (`store/diff.go`) operate strictly on canonical transcript fields with zero provider branching and zero raw-text heuristics.
4. **Blazing startup & near-zero idle footprint**:
   - Retained MyGo 1.0 reactive graph (`ui.NewSignal` / `ui.NewMemo`) with package-level interned `s.Of(...)` style bundles and virtualized `ui.Table` / `ui.List`.
   - Zero UI polling timers; live WAL changes are pushed exclusively through `store.Watch` -> `c.Post` (GUI) or Bubble Tea `tea.Cmd` (TUI).
   - Verified in headless `ui.NewTester` tests: zero untracked reads, zero owned writes, zero static effects, zero disposed memos, and zero idle frame requests.
5. **Fast Go self-iteration workflow**: Everything compiles, vets (`go tool mygo vet .`), tests (`go test ./...`), benchmarks (`--bench-startup`, `go test -bench`), and cross-compiles in seconds via `./scripts/iterate.sh` and `Makefile`.

## Package Layout

```text
native/mygo/
├── store/               # UI-free pure-Go SQLite WAL reader, ADR-0007 assembler, FTS5 search, diffs, memories, watcher, settings
│   └── testutil/        # Seeded multi-provider fixture generator matching packages/core/src/schema.sql
├── uiapp/               # MyGo 1.0 native GPU UI (Obsidian theme, signals/memos, tables, panels, ui.NewTester suite)
├── tui/                 # Charmbracelet Bubble Tea v2 + Lip Gloss v2 TUI sharing store/
├── cmd/
│   ├── obelisk-mygo/    # Native GUI entrypoint (--db, --home, --bench-startup)
│   └── obelisk-tui/     # Terminal UI entrypoint (--db, --home, --version)
├── scripts/iterate.sh   # Fast self-iteration scorecard (mygo vet + tests + release build + startup probe)
└── Makefile             # test, vet, bench, build, build-darwin, iterate
```

## Quick Start & Self-Iteration Loop

Requires **Go 1.27.3+**.

```bash
cd native/mygo

# Full fast self-iteration check (mygo vet + all tests + release builds + startup probe)
./scripts/iterate.sh

# Individual targets
make vet            # CGO_ENABLED=0 go tool mygo vet .
make test           # CGO_ENABLED=0 go test -count=1 ./...
make bench          # store + MyGo first-frame microbenchmarks
make build          # Release binaries for host OS (bin/obelisk-mygo, bin/obelisk-tui)
make build-darwin   # Cross-compile Release binaries for macOS arm64 & amd64
```

### Running the Native GUI

```bash
# Default Obelisk DB (~/.obelisk/obelisk.sqlite, OBELISK_HOME, or OBELISK_USE_XDG=1)
./bin/obelisk-mygo

# Explicit DB or OBELISK_HOME
./bin/obelisk-mygo --db /path/to/obelisk.sqlite
./bin/obelisk-mygo --home ~/custom-obelisk

# Measure headless cold-start-to-first-frame latency and heap usage
./bin/obelisk-mygo --bench-startup
```

### Running the Bubble Tea TUI

```bash
./bin/obelisk-tui
./bin/obelisk-tui --db /path/to/obelisk.sqlite
./bin/obelisk-tui --home ~/custom-obelisk
```

#### TUI Keybindings

| Key | Action |
| --- | --- |
| `1` / `2` / `3` | Switch between **Sessions**, **Memories**, and **Settings** |
| `Tab` | Switch focus between list pane and detail viewport |
| `j` / `k` or `↑` / `↓` | Move selection or scroll detail viewport |
| `/` | Focus `messages_fts` / `memories_fts` search (`Enter` apply, `Esc` clear) |
| `s` / `p` / `o` / `i` | Cycle source filter, project filter, sort order, and quiet sessions |
| `t` | Expand or collapse Thinking blocks in session timeline |
| `a` | Open subagent drilldown (or picker when multiple subagents exist); `Esc`/`Backspace` returns |
| `m` / `g` | Cycle memory status (`Active`/`Archived`/`All`); jump from memory to source session |
| `n` / `f` / `b` | Toggle `.metadata_never_index`, reveal DB path, trigger async `obelisk --build` |
| `r` / `?` / `q` | Manual refresh, help overlay, quit |

## Pinned Dependencies

- `go 1.27.3` (verified with `go1.27.5`)
- `github.com/egoist/mygo v1.0.0-beta.13` (and `tool github.com/egoist/mygo/cmd/mygo`)
- `github.com/liustack/sqlite v0.10.0` (SQLite `3.54.1` with `SQLITE_ENABLE_FTS5=1`)
- `charm.land/bubbletea/v2 v2.4.1`
- `charm.land/lipgloss/v2 v2.0.6`
- `charm.land/bubbles/v2 v2.2.2`
