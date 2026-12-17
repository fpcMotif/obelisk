# Obelisk Native Viewer (`native/rune/`)

Stage 1 macOS-first native desktop viewer for [Obelisk](../../PRODUCT.md), built in Rust with [Rune](https://github.com/anomalyco/rune) (`0.0.1`) and `rusqlite` (`0.44`, bundled SQLite + FTS5).

`obelisk-rune` opens your existing local Obelisk SQLite WAL database strictly **read-only**, delivering sub-blink cold launch, near-zero idle memory footprint via read-only OS file-backed `mmap`, and `0.0%` idle CPU (zero polling timers).

---

## Workspace Architecture

```text
native/rune/
├── Cargo.toml                  # Workspace manifest (Rust 1.99.1, edition = "2024")
├── rust-toolchain.toml         # Pinned Rust 1.99.1 toolchain
└── crates/
    ├── obelisk-store/          # UI-free read-only WAL SQLite store, ADR-0007 assembler,
    │                           # dual-schema memories resolver, settings helpers & fixtures
    └── obelisk-rune/           # Rune GPU desktop viewer & headless UI integration tests
```

### Pinned Engine & Toolchain

- **Rust Toolchain:** `1.99.1` (`edition = "2024"`, `resolver = "3"`) via [`rust-toolchain.toml`](rust-toolchain.toml).
- **Rune Dependency Pin:** Upstream `https://github.com/anomalyco/rune.git` at `dev` rev `8cdd6d5874b2b586afece4ed7918d20fb555ea3a` (`rune`, `rune-kit`, `rune-theme-opencode`, `rune-headless`), with zero `[patch.crates-io]` overrides required.

---

## Storage Path Resolution & Read-Only WAL Contract

`obelisk-store` resolves paths identically to `packages/core/src/paths.ts`:

1. **`OBELISK_HOME`** (when non-whitespace; leading `~` / `~/` expanded; preserves internal/trailing path whitespace) → `<OBELISK_HOME>/obelisk.sqlite` (`Custom` layout).
2. **Existing `~/.obelisk` directory** (takes precedence over `OBELISK_USE_XDG=1`) → `~/.obelisk/obelisk.sqlite` (`Legacy` layout).
3. **`OBELISK_USE_XDG=1`** (exact `"1"`) → `$XDG_DATA_HOME/obelisk/obelisk.sqlite` (default `~/.local/share/obelisk/obelisk.sqlite`) and `$XDG_CONFIG_HOME/obelisk/settings.json` (`Xdg` layout).
4. **Fallback default** → `~/.obelisk/obelisk.sqlite` (`Legacy` layout).

### Read-Only SQLite Connection & Pragmas

Connections open with `SQLITE_OPEN_READ_ONLY | SQLITE_OPEN_NO_MUTEX` (never `SQLITE_OPEN_CREATE` — a missing database transitions cleanly to a calm empty state without creating a 0-byte file) and apply:

```sql
PRAGMA busy_timeout = 250;
PRAGMA query_only = ON;
PRAGMA cache_size = -16000;
PRAGMA temp_store = MEMORY;
PRAGMA mmap_size = 268435456; -- 256 MiB read-only OS page-cache window
```

- **Clean file-backed memory:** Read pages stay in the OS unified clean file cache (`mmap_size = 256 MiB`) rather than dirty anonymous heap, and `sqlite3_db_release_memory` trims unpinned `pcache` allocations after queries (`~5 KiB` idle heap).
- **Writer-lease safety (ADR-0006):** The viewer never acquires write locks and **never** writes `__app_heartbeat__` to `index_state`, allowing CLI passive refreshes and `obelisk --build` to run concurrently without contention.
- **Read-only mount fallback:** If a cleanly closed WAL database resides inside a `0555` read-only snapshot directory with no `-shm` sidecar (`SQLITE_READONLY_CANTINIT`, extended code `1544`), `obelisk-store` automatically reopens via `file:<encoded>?immutable=1`.

---

## Core Architectural Seams

### 1. Canonical Session Detail Seam (ADR-0007)

`obelisk_store::assemble_session_detail` and `obelisk_rune`'s timeline model (`timeline_model.rs`, `views/timeline.rs`) enforce **zero provider branching** and **zero raw-text heuristics**:

- Strictly `'visible'`-only display filtering (`NULL` or `'visible'`; `'inactive'`, `'hidden'`, and unknown values are excluded from timelines and default FTS retrieval).
- Preserves source emission order of tool calls via mandatory `ORDER BY tc.rowid ASC`.
- Folds `:think` parent-linked reasoning and consecutive assistant thinking runs, merges assistant `tool_use` runs across empty `tool_result` carriers, folds `skill_instructions` into standalone `Skill` cards, and links `tool_results`, `subagents` (with ADR-0010 sidechain token null-fill), and `workflows` / `workflow_agents`.
- Subagent transcripts (`load_subagent_detail`) render through the exact same canonical assembler and virtualized timeline component with breadcrumb back-navigation.

### 2. Dual-Schema Sync-Ready Memories

`obelisk-store` inspects `PRAGMA table_info(memories)` on open so it works unmodified against both:

- **Stock Core `schema.sql` (11 columns):** Resolves markdown bodies from local `path` with graceful missing-file states.
- **Sync-Ready Extended `memories` (`id`, `body`, `updated_at`, `deleted_at`):** Renders inline SQLite `body` directly with zero disk I/O (even when `path` references another machine), falls back to local `path` when `body` is `NULL`, orders by `COALESCE(updated_at, created_at) DESC, id DESC`, and filters `Active` vs `Archived` tombstones (`deleted_at`).

### 3. Performance & Launch Design

- **Sub-blink Frame 1:** `main.rs` prewarms Metal on macOS (`rune::prewarm_gpu()`) and defers all SQLite opening and queries to `App::on_ready` on a dedicated `rune::task::serve("obelisk-sqlite")` background thread, landing hydrated state via `tx.instant()`.
- **Virtualized lists everywhere:** Both the session catalogue (`68 pt` uniform rows with 3px logarithmic Obelisk age bars) and variable-height session timelines (`El::virtual_rows` + `.virtual_row_estimates` + `rune::memo`) mount only visible viewport rows, taking `CommitKind::Remount` on scroll without re-running `view()`.
- **Bounded tool previews (`16 KiB`):** Large `tool_calls.input_json` and `tool_results.content` blobs load bounded inline previews first and fetch full payloads lazily on demand.
- **Zero-polling refresh (`0.0%` idle CPU):** `AppSpec::poll` returns `false` at rest; external WAL updates are detected on refresh via `PRAGMA data_version` and `-wal` metadata (`WalChangeStamp`).

---

## Build, Test & Headless Verification Commands

Run all commands from `native/rune/` (use an isolated `CARGO_TARGET_DIR` such as `/tmp/obelisk-target` if running alongside repository-wide ESLint checks, and do not run `cargo doc` into an uncleaned `./target` directory):

```bash
# 1. Run store contract tests (paths, read-only WAL pragmas, FTS5, ADR-0007, dual-schema memories, settings)
CARGO_TARGET_DIR=/tmp/obelisk-target cargo test -p obelisk-store --locked

# 2. Run headless native UI end-to-end flow tests (no X11, Wayland, or GPU required!)
CARGO_TARGET_DIR=/tmp/obelisk-target cargo test -p obelisk-rune --locked

# 3. Lint both crates with Clippy
CARGO_TARGET_DIR=/tmp/obelisk-target cargo clippy --workspace --tests --locked -- -D warnings

# 4. Measure headless cold-frame & SQLite hydration latency
CARGO_TARGET_DIR=/tmp/obelisk-target cargo run -p obelisk-rune --locked -- --bench-startup

# 5. Export headless accessibility & layout overflow JSON tree or 2x Retina PNG screenshots
CARGO_TARGET_DIR=/tmp/obelisk-target cargo run -p obelisk-rune --locked -- --tree /tmp/obelisk-tree.json
CARGO_TARGET_DIR=/tmp/obelisk-target cargo run -p obelisk-rune --locked -- --snap /tmp/obelisk-sessions.png
CARGO_TARGET_DIR=/tmp/obelisk-target cargo run -p obelisk-rune --locked -- --tab memories --snap /tmp/obelisk-memories.png
CARGO_TARGET_DIR=/tmp/obelisk-target cargo run -p obelisk-rune --locked -- --scene light --tab settings --snap /tmp/obelisk-settings-light.png

# 6. Build optimized stripped release binary
CARGO_TARGET_DIR=/tmp/obelisk-target cargo build --release -p obelisk-rune --locked
```
