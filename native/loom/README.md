# Obelisk Loom Viewer (`native/loom`)

Stage 1 native macOS read-only observability and memory-inspection viewer for Obelisk, built with Swift 6, [`TelegramMessenger/Loom`](https://github.com/TelegramMessenger/Loom), and system `libsqlite3`.

`obelisk-loom` reads the existing Obelisk SQLite WAL index (`obelisk.sqlite`) directly without running an indexing daemon, acquiring the writer lease, or altering `packages/core/src/schema.sql`.

## Architecture

```text
native/loom/
├── Package.swift                     # SwiftPM manifest (macOS 14+ GUI + Linux headless core/CLI)
├── Sources/
│   ├── CSQLite/                      # Linux systemLibrary target (pkg-config: sqlite3)
│   ├── ObeliskLoomCore/              # Portable Swift 6 read-only core (macOS & Linux)
│   │   ├── ObeliskPaths.swift        # OBELISK_HOME / ~/.obelisk / XDG path & settings.json resolver
│   │   ├── BridgeValue.swift         # Sendable value representation & JSON codec
│   │   ├── Models.swift              # Homogeneous record encoders & allowlisted editor URLs
│   │   ├── SHA256.swift              # Pure-Swift FIPS 180-4 SHA-256 for memory content hashes
│   │   ├── SQLiteClient.swift        # Read-only WAL client, pragmas, FTS5 search & UDFs
│   │   ├── SessionDetailAssembler.swift # Canonical ADR-0007 provider-blind transcript assembler
│   │   ├── MemorySyncSeam.swift      # Track 3 sync-ready MemoryRecord isolation & redaction seam
│   │   ├── HostDispatcher.swift      # 14-function obelisk.* host dispatcher & obelisk --build runner
│   │   └── MeasureRunner.swift       # Launch-to-first-frame & resident/footprint memory profiler
│   └── ObeliskLoomApp/               # Executable target `obelisk-loom`
│       ├── main.swift                # CLI flags, AppKit window/menu/appearance host & --measure
│       ├── LoomBridge.swift          # BridgeValue <-> LoomCore.Value & 14 obelisk.* bindings
│       ├── FSEventsWatcher.swift     # Coalesced CoreServices FSEvents watcher for live WAL updates
│       └── Loom/                     # Bundled declarative .loom UI, manifest, mocks & tests
│           ├── obelisk.library.json
│           ├── app.loom
│           ├── app.mock.json
│           └── app.test.loom
└── Tests/
    └── ObeliskLoomCoreTests/         # Seeded SQLite WAL, ADR-0007 parity, safety & measure tests
```

## Requirements

- **macOS (Native GUI & `--measure` first-frame benchmark)**:
  - macOS 14.0 (Sonoma) or newer
  - Swift 6.0+ / Xcode 16+ (`AppKit`, `CoreServices`, `QuartzCore`, system `libsqlite3`)
- **Linux (Headless core, `ObeliskLoomCoreTests`, `loomc`, and `--measure`)**:
  - Swift 6.0+
  - `libsqlite3-dev` and `pkg-config`
  - `loomc` CLI for `.loom` static checks and fixture tests
- **Optional CLI integration**:
  - `obelisk` on `PATH` (or `OBELISK_BIN=/path/to/obelisk`) for triggering `obelisk --build` from the Settings view.

## Build, Test, and Verification Commands

Run all SwiftPM commands from `native/loom/`:

```bash
cd native/loom

# 1. Validate .loom screens, theme/loop lints, and library manifest
loomc check Sources/ObeliskLoomApp/Loom \
  --library Sources/ObeliskLoomApp/Loom/obelisk.library.json \
  --trust app

# 2. Run declarative .test.loom UI & virtualization tests against app.mock.json
loomc test Sources/ObeliskLoomApp/Loom \
  --library Sources/ObeliskLoomApp/Loom/obelisk.library.json \
  --trust app

# 3. Build debug & release binaries
swift build
swift build -c release

# 4. Run the ObeliskLoomCore XCTest suite (seeded SQLite WAL, ADR-0007 parity, safety)
swift test

# 5. Verify bundled Loom resources & 14-function host manifest parity
.build/release/obelisk-loom --verify-loom

# 6. Measure cold DB open, initial catalogue query, Loom compile, first frame, and memory
.build/release/obelisk-loom --measure
.build/release/obelisk-loom --measure --db /path/to/obelisk.sqlite
```

### Launching the Viewer (macOS)

```bash
# Resolve database automatically (OBELISK_HOME -> ~/.obelisk -> OBELISK_USE_XDG=1)
.build/release/obelisk-loom

# Open an explicit SQLite database file
.build/release/obelisk-loom --db ~/.obelisk/obelisk.sqlite
```

### CLI Options

| Flag | Description |
| --- | --- |
| `--db <path>` | Open an explicit `obelisk.sqlite` file instead of resolving default storage paths. |
| `--measure` | Run cold SQLite open, initial query, `.loom` compile, first-frame layout/render (macOS), and memory measurement; print JSON to stdout and exit `0`. |
| `--verify-loom` | Verify bundled `Loom/app.loom` and `Loom/obelisk.library.json` exist in `Bundle.module` and match `HostDispatcher.libraryFunctionSpecs` 1-for-1. |
| `--help`, `-h` | Print CLI usage and exit `0`. |

## Storage Path Resolution

`ObeliskPaths.resolve` matches `@obelisk/core` (`packages/core/src/paths.ts`) verbatim:

1. `OBELISK_HOME`: highest precedence (`~` and `~/` expanded; non-empty paths preserve trailing spaces; relative paths fail with exit code `2` and `"OBELISK_HOME must be an absolute path or begin with ~"`).
2. Existing `~/.obelisk`: takes precedence even when `OBELISK_USE_XDG=1` is set.
3. `OBELISK_USE_XDG=1` (strictly `"1"`): uses `$XDG_CONFIG_HOME/obelisk` (default `~/.config/obelisk`) and `$XDG_DATA_HOME/obelisk` (default `~/.local/share/obelisk`).
4. Fallback: `~/.obelisk`.

## Read-Only WAL, Writer-Lease, and Security Guarantees

1. **Read-Only SQLite Connection**:
   - Opens `obelisk.sqlite` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` (never `SQLITE_OPEN_CREATE`; missing databases render an uninitialized state without creating an empty file).
   - Applies bounded read-only pragmas on open: `busy_timeout = 250`, `cache_size = -16384` (16 MiB cap), `mmap_size = 67108864` (64 MiB cap), `temp_store = MEMORY`, and `query_only = ON`.
   - Falls back to `file:<path>?immutable=1` strictly when neither `-wal` nor `-shm` exists and a read-only directory/file prevents WAL shared-memory creation.
2. **Zero Writer-Lease or Daemon Interference**:
   - Never opens, creates, or locks `writer.lock.sqlite`.
   - Never writes `__app_heartbeat__` or `__app_last_successful_build__` in `index_state`, so passive-pull `obelisk` CLI queries and `obelisk --build` continue indexing concurrently while `obelisk-loom` is running.
   - Tracks `(st_dev, st_ino)` on `obelisk.sqlite` and automatically reopens the read-only handle when `FSEvents` observes an atomic rebuild replacement.
3. **Spotlight Contention Mitigation**:
   - Surfaces `<dataDir>/.metadata_never_index` status in Settings and supports explicit 0-byte marker creation to prevent macOS `mds_stores` from scanning `obelisk.sqlite-wal`.
4. **Canonical Transcript Seam (ADR-0007) & Track 3 Memory Privacy Seam**:
   - `SessionDetailAssembler` never branches on `source` / provider name and never parses raw message text to infer provider semantics.
   - `MemorySyncSeam` operates strictly over `[MemoryRecord]` (dynamically adapting to optional `body`, `updated_at`, `content_hash`, and `sync_version` columns via `PRAGMA table_info(memories)`) with zero access to transcript or session tables.
5. **Untrusted Path & Editor Handoff Safety**:
   - Transcript content is treated as untrusted input.
   - Finder reveal uses `NSWorkspace.shared.activateFileViewerSelecting` and never passes `file://` URLs to `NSWorkspace.shared.open` (which would execute `.app`, `.command`, or `.sh` bundles on macOS).
   - File links in transcripts and memories are resolved through `realpath`, verified to be regular files (`S_IFREG`) strictly inside allowlisted session `project_path`/`cwd` or memory project roots, and handed off via allowlisted editor URL schemes (`vscode`, `vscode-insiders`, `cursor`, `windsurf`, `zed`).

## License

Copyright (C) 2026 tommy0103 and contributors.
Licensed under [`AGPL-3.0-only`](../../LICENSE).
`TelegramMessenger/Loom` is fetched via Swift Package Manager under its upstream MIT license.
