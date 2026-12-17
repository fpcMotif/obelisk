# Obelisk Stage 1 Native Viewer (`zig-nanoui`)

Thin, low-memory, macOS-first Stage 1 native desktop viewer for [Obelisk](../../README.md), written in Zig (`0.18.0-dev.1385+f20d3fbca`), [`nanoui`](https://github.com/justrach/nanoui), and system `libsqlite3` (linked via `linkSystemLibrary("sqlite3", .{})` with direct `extern "c"` C ABI declarations in `src/store.zig`, since Zig `0.18.0-dev` removed the `@cImport` builtin).

## Design & Performance

- **100% Compatible Read-Only SQLite Store (`src/store.zig`)**: Opens the existing Obelisk database (`~/.obelisk/obelisk.sqlite`, respecting `OBELISK_HOME` and `OBELISK_USE_XDG=1` with the exact precedence of `packages/core/src/paths.ts`) using `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` in WAL mode with:
  - `PRAGMA busy_timeout = 250`
  - `PRAGMA cache_size = -16000` (~16 MiB bounded page cache ceiling)
  - `PRAGMA temp_store = MEMORY`
  - `PRAGMA mmap_size = 67108864` (64 MiB read-only memory-mapped window)
  - `PRAGMA query_only = ON`
- **Zero UI Coupling in Storage & Projection**: `src/paths.zig`, `src/types.zig`, and `src/store.zig` compile as an independent UI-free Zig module (`store`) with zero `nanoui` imports.
- **Canonical Transcript Seam (ADR 0007)**: Projects session timelines, thinking blocks, skill instructions, tool calls/results, unified diffs, subagents (with ADR 0010 derived token fallback), workflows, and summaries without branching on provider names or parsing raw message text heuristics.
- **Bounded Arena-Per-Slice Memory & Zero Idle CPU**:
  - Separate arenas for the active catalogue page, active session detail snapshot, memories view, and settings diagnostics free previous heavy diffs/tool outputs immediately on navigation.
  - Event-driven `nanoui` loop with zero background polling timers (`0.0%` idle CPU) and virtualized uniform lists (`ui.list`) for constant `O(viewport)` frame work.

## Stage 1 Vertical Slice

1. **Sessions**: Live `messages_fts` full-text search (with automatic quoted-token & `OR` fallback on punctuation/operators), dynamic `source` and `project` filters, untitled/quiet toggle, and virtualized session list.
2. **Session Detail**: Chronological visible timeline, collapsible thinking and skill instructions, auditable tool call cards, line-numbered unified diffs (`+adds` / `-dels`), terminal command blocks, workflow phase summaries, and expandable inline subagent timelines.
3. **Memories**: Sync-ready memory list and markdown detail inspector exposing `id`, `body` (supporting inline sync column, local markdown file read, and summary fallback), `updated_at`, and `deleted_at` tombstones, plus `memories_fts` search and one-click jump to source session.
4. **Settings**: Resolved storage layout and paths, live SQLite pragma diagnostics, `.metadata_never_index` Spotlight WAL-contention guard check/creator, and non-blocking index rebuild via `obelisk --build`.

## Building & Testing

Standard macOS or Linux environment:

```sh
cd native/zig-nanoui
zig build test
zig build -Doptimize=ReleaseFast
```

Build a macOS `.app` bundle (`zig-out/Obelisk.app`):

```sh
cd native/zig-nanoui
zig build -Doptimize=ReleaseFast bundle
```

### Nix on macOS (`nix-darwin` / `nix develop`)

When invoking Zig inside a Nix shell on macOS, clear Nix's C compiler and linker flags so Apple's macOS system SDK frameworks and `libsqlite3` resolve cleanly:

```sh
cd native/zig-nanoui
env -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS zig build test
env -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS zig build -Doptimize=ReleaseFast
env -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS zig build -Doptimize=ReleaseFast bundle
```

## CLI Flags

- `zig-out/bin/obelisk-native` — Launch the native desktop viewer window.
- `zig-out/bin/obelisk-native --diagnostics` (or `--check-db`) — Resolve storage paths, open SQLite read-only, print JSON diagnostics to stdout, and exit `0`.
- `zig-out/bin/obelisk-native --help` — Print usage information.

## License

Copyright (C) 2026 tommy0103 and contributors. Licensed under `AGPL-3.0-only`.
