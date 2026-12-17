# Obelisk Native Shell Viewer (`native/nsh/`)

<!-- Copyright (C) 2026 tommy0103 and contributors. -->
<!-- SPDX-License-Identifier: AGPL-3.0-only -->

Thin, low-memory Stage 1 macOS-first native desktop viewer for Obelisk built on
[`longbridge/nsh`](https://github.com/longbridge/nsh) (`v0.10.0`, satisfying `v0.8.1+`),
with AppKit as the primary macOS backend, GPUI (`--target gpui`) and GTK 4 (`--target linux`)
supported as secondary desktop targets, and a Rust `nshm` extension crate under
`ext/obelisk-store/` owning all SQLite WAL reads, FTS5 queries, ADR-0007 session-detail
assembly, and OS-native live file watching.

## Architecture

```text
native/nsh/
├── App.tsx                       # Desktop window shell, hidden system TitleBar, menus & keymap
├── App.test.tsx                  # NSH headless UI & `--trace` verification suite
├── DESIGN.md                     # Semantic token standards, `src/ui/` rules & Motion Inventory
├── nsh.json                      # NSH app manifest (com.obelisk.viewer, theme.json, obelisk-store)
├── theme.json                    # Calm/exact/auditable light & dark semantic tokens
├── src/
│   ├── store.ts                  # Single TSX reactive store over `ObeliskStore` + live watcher
│   ├── format.ts                 # Display formatters (timestamps, durations, tokens, bytes)
│   ├── ui/                       # Styled component layer wrapping `nsh/base` primitives
│   └── views/                    # SessionsPane, SessionTimelinePane, MemoriesPane, SettingsPane
└── ext/
    └── obelisk-store/            # Rust `nshm` crate (`#[native_module("obelisk-store")]`)
        ├── Cargo.toml
        ├── src/
        │   ├── lib.rs            # `ObeliskStore` #[class] & `ObeliskFixture` #[module]
        │   ├── types.rs          # Typed `#[derive(JsObject)]` structs (zero JSON string copying)
        │   ├── paths.rs          # Exact port of `packages/core/src/paths.ts` (`OBELISK_HOME` / XDG)
        │   ├── db.rs             # Read-only WAL `rusqlite` handle & pragma audit
        │   ├── catalogue.rs      # Single-hop bootstrap, source/project filters & `messages_fts`
        │   ├── session_detail.rs # Provider-independent ADR-0007 timeline assembler, diffs & subagents
        │   ├── memories.rs       # Sync-ready memory records (`id`, `body`, `updated_at`, `deleted_at`)
        │   ├── settings.rs       # `.metadata_never_index` Spotlight shield & `obelisk --build` runner
        │   ├── watcher.rs        # Zero-idle-CPU OS watcher (`FSEvents` on macOS / `inotify` on Linux)
        │   └── fixture.rs        # Seeded WAL `obelisk.sqlite` fixture from `packages/core/src/schema.sql`
        └── tests/
            └── store_integration.rs
```

## Read-Only SQLite WAL Tuning (`ext/obelisk-store`)

Every viewer connection opens `obelisk.sqlite` with `SQLITE_OPEN_READ_ONLY | SQLITE_OPEN_NO_MUTEX`
(never creating or mutating an uninitialized database) and applies:

| Pragma | Value | Purpose |
| --- | --- | --- |
| `query_only` | `ON` | Defense-in-depth read-only enforcement |
| `busy_timeout` | `250` | 250 ms bounded wait matching `packages/core/src/db.ts` & ADR 0006 |
| `cache_size` | `-16000` | ~16 MiB page-cache ceiling protecting idle RAM |
| `temp_store` | `MEMORY` | In-memory temporary B-trees for FTS/sort passes |
| `mmap_size` | `67108864` | Bounded 64 MiB memory-mapped read window for fast timeline scans |

Storage path resolution matches `packages/core/src/paths.ts` identically:
1. `OBELISK_HOME` (highest precedence, leading `~` expanded, relative paths rejected),
2. Existing `~/.obelisk` legacy directory,
3. `OBELISK_USE_XDG=1` (`$XDG_CONFIG_HOME/obelisk` + `$XDG_DATA_HOME/obelisk`),
4. Default `~/.obelisk`.

## Commands

```sh
# 1. Run Rust unit & integration tests against the seeded WAL obelisk.sqlite fixture
cargo test --manifest-path native/nsh/ext/obelisk-store/Cargo.toml

# 2. Typecheck Rust crate + generated TypeScript declarations + TSX UI
cd native/nsh
nsh check

# 3. Bundle & compile TSX bytecode + verify zero warnings
nsh build

# 4. Run headless UI flow tests with first-frame & commit trace metrics
nsh test --trace

# 5. Launch or package on macOS (AppKit primary, GPUI optional)
nsh run --target macos
nsh package --target macos --sign -
nsh run --target gpui
```
