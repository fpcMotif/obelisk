<!-- Copyright (C) 2026 tommy0103 and contributors. -->
<!-- SPDX-License-Identifier: AGPL-3.0-only -->

# Obelisk Native Viewer (`rust-gpui` — Stage 1)

Thin, low-memory, macOS-first Stage 1 native desktop viewer for Obelisk built with **Rust**, **GPUI 0.3**, **`rusqlite`** (linking system `/usr/lib/libsqlite3.dylib` on macOS and system `libsqlite3.so` on Linux), and **`notify`** (FSEvents on macOS, `inotify` on Linux).

## Design Goals

- **Zero write contention with Obelisk CLI / Daemon:** Opens `~/.obelisk/obelisk.sqlite` strictly read-only (`SQLITE_OPEN_READ_ONLY | SQLITE_OPEN_NO_MUTEX`, `PRAGMA query_only = ON`) in WAL mode with `PRAGMA busy_timeout = 250`, bounded `PRAGMA cache_size = -16000` (16 MiB page-cache ceiling), `PRAGMA temp_store = MEMORY`, and bounded `PRAGMA mmap_size` (64 MiB default).
- **Instant cold launch & near-zero idle footprint:** Renders the initial window frame immediately while loading only the first 100-row catalogue slice and lightweight facet counts. No background polling timers run at idle — live WAL refresh parks completely on kernel FSEvents / `inotify` notifications with a trailing debounce.
- **Strict ADR 0007 conformance:** `obelisk-store::assembler` ports `packages/core/src/session-detail.ts` without a single provider-specific branch or raw-text heuristic.
- **Stage 2 & Stage 3 ready:**
  - `obelisk-store::StorageEngine` isolates every read query behind a UI-free trait seam ready for Stage 2 APFS/VFS tuning (`pread` byte-offset pointers, zstd cold blobs) or Turso Database differential benchmarks.
  - `MemoryRecord` exposes the four Stage 3 sync-ready fields (`id`, `body`, `updated_at`, `deleted_at`) plus `content_hash`, reading `body` and `updated_at` directly from SQLite columns when present and seamlessly falling back to local markdown files / `COALESCE(deleted_at, created_at)` on unmodified Stage 1 databases.

## Workspace Layout

- `crates/obelisk-store`: 100% UI-free storage crate (`paths`, `db`, `assembler`, `watcher`, `ops`) + seeded SQLite integration suite (`tests/integration_store.rs`).
- `crates/obelisk-gpui`: Native GPUI desktop client implementing the Stage 1 vertical slice:
  1. **Virtualized Sessions Catalogue** (`uniform_list`, `messages_fts` search with snippets & jump-to-message, source/project pills, quiet-session toggle).
  2. **Virtualized Session Detail Timeline** (`list` / `ListState` mounting visible rows only, collapsible thinking/system/skill/workflow disclosures, prefix/suffix line diffs, terminal/CodeAct/JSON tool outputs, and breadcrumb **Subagent Drilldown**).
  3. **Memories List + Detail** (Active/Archived filter, search via `memories_fts`, sync-ready `id` / `body` / `updated_at` / `deleted_at` inspector, jump to source session, reveal markdown file).
  4. **Settings** (storage layout & paths, live SQLite pragma diagnostics, `.metadata_never_index` Spotlight guard check/creation, safe path reveal, and non-blocking `obelisk --build` trigger).

## Build & Verify

```bash
cd native/rust-gpui
cargo test --workspace --all-targets
cargo build --release -p obelisk-gpui
./target/release/obelisk-gpui --smoke-check
```
