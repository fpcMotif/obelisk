# Obelisk Native Companion (`native/scriptc`)

Thin Stage 1 read-only native macOS companion viewer and headless verification CLI for Obelisk, compiled ahead-of-time from strict TypeScript to a standalone native binary (`dist/obelisk-scriptc`) and macOS app bundle (`dist/Obelisk.app`) with [`vercel-labs/scriptc`](https://github.com/vercel-labs/scriptc).

## Architecture

Stage 1 pairs Obelisk's canonical TypeScript query, transcript-assembly, diff-formatting, and path-safety logic with a zero-WebView Objective-C/C native shim linked via `ffi.json` (`ffi_format: 7`):

- **TypeScript core (`src/`)**
  - `paths.ts` — exact `packages/core/src/paths.ts` path resolution (`OBELISK_HOME`, `~/.obelisk` legacy precedence, `OBELISK_USE_XDG=1`), `settings.json` inspection, and best-effort `.metadata_never_index` Spotlight guard management.
  - `db-queries.ts` — read-only SQLite catalogue, source/project filter lists, `messages_fts` search with safe FTS5 token fallback, session/subagent detail loading (`ORDER BY tc.rowid`), per-session file allowlist roots, and dual-schema sync-ready memory queries.
  - `session-detail.ts` — strict [ADR-0007](../../docs/adr/0007-canonical-transcript-session-detail-seam.md) canonical transcript projection (`assembleSessionDetailFromRows`) with zero provider branching and zero text heuristics.
  - `diff-format.ts` — timeline row projection, unified `Edit` diffs (`old_string` / `new_string`), raw patch blocks (`*** Begin Patch`), tool call/result views, memory detail formatting, and settings diagnostics.
  - `file-safety.ts` — deny-by-default file-reference validation (`realpath` containment both before and after symlink resolution, regular-file verification, `.app` bundle rejection).
  - `app-controller.ts` — interactive 3-mode viewer controller (`Sessions`, `Memories`, `Settings`) with virtualized list updates, FTS5 in-session match context, subagent switching, evidence jump from memories back to raw sessions, and non-blocking `obelisk --build` execution.
  - `headless-cli.ts` & `main.ts` — deterministic JSON `--headless` CLI for automated parity tests alongside GUI launch (ignoring macOS LaunchServices `-psn_*` bundle arguments).
- **Native FFI shim (`c/` + `ffi.json`)**
  - `c/sqlite_shim.c` — portable C11 wrapper over system `libsqlite3` (`-lsqlite3`) enforcing strict read-only WAL connection rules and registering the deterministic `catalogue_contains(title, project, branch, needle)` scalar helper.
  - `c/macos_appkit.m` — macOS 14+ Objective-C (`-fobjc-arc`) UI and OS integration backed by `AppKit`, `CoreServices` (`FSEvents`), and `Foundation`: virtualized view-based `NSTableView`s for sidebar and timeline panes, attributed diff/code `NSTextView`, safe Finder selection via `NSWorkspace.activateFileViewerSelectingURLs:` (never `openURL:` / `openFile:`), background `NSTask` runner for `obelisk --build`, and an idle-blocking `NSApp` runloop (`uiNextEvent(-1)`, 0% idle CPU).
  - `c/linux_headless.c` — portable POSIX C11 headless platform shim (`fork`/`execvp`/`waitpid` for `obelisk --build` and `OBELISK_TEST_REVEAL_LOG` verification) enabling headless compilation and tests on Linux CI.

## Toolchain Requirement (`scriptc@0.6.0`)

`native/scriptc/package.json` pins `scriptc` to **`0.6.0`**. `scripts/build.sh` reads the expected version from `package.json`, installs local dependencies with `npm ci` if `./node_modules/.bin/scriptc` is absent, and verifies `./node_modules/.bin/scriptc --version` matches `0.6.0` — never falling back to an unpinned `scriptc` on `PATH`.

## Read-Only SQLite & WAL Concurrency Contract

In accordance with [ADR-0006](../../docs/adr/0006-write-transaction-rollback-and-concurrency.md), the Stage 1 viewer never acquires the writer lease, never runs DDL or migrations, and never mutates `obelisk.sqlite`. Every connection opens via `sqlite3_open_v2(..., SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL)` and applies connection-local read-safe pragmas only:

| Setting | Value | Purpose |
| --- | --- | --- |
| `busy_timeout` | `250` ms | Bounded wait across concurrent CLI/daemon WAL commits |
| `query_only` | `1` (`ON`) | Rejects accidental write statements at the SQLite engine layer |
| `temp_store` | `2` (`MEMORY`) | Keeps temporary sort/group B-trees in memory without temp disk writes |
| `cache_size` | `-16384` (16 MB) | Capped page cache ceiling per connection |
| `mmap_size` | `67108864` (64 MB) | Bounded memory-mapped read window for catalogue and transcript scans |

When `autoRefresh` is enabled in `settings.json` (default `true`), `FSEvents` watches `dataDir` (`kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer`) and posts an application-defined `NSEvent` to wake the idle runloop and refresh read-only queries while preserving the selected session, subagent, memory, and timeline row UUIDs.

## Storage Paths & Spotlight Guard

`resolveObeliskPaths()` matches `packages/core/src/paths.ts` precedence on macOS and Linux:

1. **`OBELISK_HOME` (`layout: 'custom'`)** — expands leading `~` (rejecting relative paths) and sets `configDir = dataDir = resolve(OBELISK_HOME)`.
2. **Existing `~/.obelisk` (`layout: 'legacy'`)** — when `OBELISK_HOME` is unset and `~/.obelisk` exists on disk, `~/.obelisk` takes precedence even if `OBELISK_USE_XDG=1`.
3. **`OBELISK_USE_XDG=1` (`layout: 'xdg'`)** — when `OBELISK_HOME` is unset and `~/.obelisk` does not exist, resolves `configDir` under `$XDG_CONFIG_HOME/obelisk` (`~/.config/obelisk`) and `dataDir` under `$XDG_DATA_HOME/obelisk` (`~/.local/share/obelisk`).
4. **Default (`layout: 'legacy'`)** — `configDir = dataDir = ~/.obelisk`.

When `dataDir` already exists and is writable, the viewer best-effort creates the zero-byte `<dataDir>/.metadata_never_index` marker so macOS Spotlight (`mds_stores`) does not contend on `obelisk.sqlite-wal` during active agent sessions.

## Canonical Transcript Projection (ADR-0007) & Sync-Ready Memories

- **ADR-0007 Transcript Seam**: `loadSessionDetailFromDb` and `loadSubagentDetailFromDb` feed raw table rows directly into `assembleSessionDetailFromRows` without inspecting `source` or parsing message prose for provider semantics. Only `visibility = 'visible'` records enter assembly; `tool_calls` preserve `ORDER BY tc.rowid`; `:think` parts, consecutive thinking blocks, `skill_instructions`, and tool calls/results/subagents/workflows assemble identically to `@obelisk/core`.
- **Sync-Ready Memory Model**: `queryMemories` inspects `PRAGMA table_info(memories)` read-only so both stock `schema.sql` databases and sync-extended schemas expose `{ id, body, updated_at, deleted_at }`:
  - `body` resolves from inline SQL `memories.body` when present (`body_source: 'inline'`), falling back to reading the UTF-8 markdown file at `memories.path` (`body_source: 'file'`), or `null` when missing (`body_source: 'missing'`).
  - `updated_at` projects `COALESCE(m.updated_at, m.deleted_at, m.created_at)` when `updated_at` exists on `memories`, or `COALESCE(m.deleted_at, m.created_at)` on stock `schema.sql`.
  - Selecting a memory with a `session_id` enables **Jump to Session**, returning directly to the underlying transcript evidence.

## Build & Verification Commands

```bash
# Release build (produces native/scriptc/dist/obelisk-scriptc, plus dist/Obelisk.app on macOS)
npm --prefix native/scriptc run build

# Development build with line tables (--optimization=dev --debug=line-tables)
npm --prefix native/scriptc run build:dev

# Static compilation coverage check
npm --prefix native/scriptc run coverage
```

Triggering index builds from the viewer or `--headless settings --trigger-build` invokes `$OBELISK_CLI_BIN --build` when `OBELISK_CLI_BIN` is set, or `obelisk --build` from `PATH`.

## Headless Verification CLI (`--headless`)

Every `--headless` subcommand writes deterministic JSON to `stdout` and exits `0` on success or `1` with an actionable diagnostic on `stderr`:

```bash
# Resolve active storage layout and file paths
./native/scriptc/dist/obelisk-scriptc --headless paths

# Verify read-only SQLite connection pragmas
./native/scriptc/dist/obelisk-scriptc --headless pragmas [--db <path>]

# Query session catalogue, filter lists, and FTS5 message search
./native/scriptc/dist/obelisk-scriptc --headless catalogue [--db <path>] [--source <s>] [--project <p>] [--search <q>] [--quiet | --titled] [--limit <n>] [--offset <n>]
./native/scriptc/dist/obelisk-scriptc --headless sources [--db <path>]
./native/scriptc/dist/obelisk-scriptc --headless projects [--db <path>] [--source <s>]
./native/scriptc/dist/obelisk-scriptc --headless search <query> [--db <path>] [--session <id>] [--source <s>] [--project <p>] [--limit <n>]

# Assemble ADR-0007 session detail, subagent detail, and formatted timeline rows
./native/scriptc/dist/obelisk-scriptc --headless session <sessionId> [--db <path>]
./native/scriptc/dist/obelisk-scriptc --headless subagent <agentId> [--db <path>]
./native/scriptc/dist/obelisk-scriptc --headless timeline <sessionId> [--db <path>]

# Query sync-ready memories (stock and extended schemas)
./native/scriptc/dist/obelisk-scriptc --headless memories [--db <path>]

# Read settings snapshot, ensure .metadata_never_index, or run obelisk --build
./native/scriptc/dist/obelisk-scriptc --headless settings [--db <path>] [--ensure-spotlight-guard] [--trigger-build] [--wait-build-ms <ms>]

# Verify safe file-reference resolution and reveal allowlisting
./native/scriptc/dist/obelisk-scriptc --headless reveal --path <candidate> [--session <sessionId>] [--cwd <cwd>] [--trusted] [--db <path>]
```
