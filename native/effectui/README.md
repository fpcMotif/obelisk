# Obelisk Effect UI (`native/effectui`)

Native Stage 1 desktop viewer for Obelisk coding-agent session transcripts and durable memories, built on Effect 4's host-agnostic UI architecture (`effect/ui`) with a macOS 15+ SwiftUI + JavaScriptCore host (`effect-swiftui`) and a strictly read-only system `libsqlite3` WAL store.

---

## Architecture & Portability Boundary

The package is split into three strict layers so every UI component, state machine, query, and ADR-0007 transcript assembler remains 100% platform-free and mounts unchanged on `effect-swiftui`, `effect/ui/testing`, or future `Renderer.Host<Node>` targets (NativeScript, NSH):

```text
native/effectui/
├── src/
│   ├── app/                  # Platform-free UI & domain layer (effect@4.2.1 only)
│   │   ├── vocabulary.ts     # PortableElements ("obelisk-ui", Host: never)
│   │   ├── schemas.ts        # Effect/Schema wire DTOs & SQLite row contracts
│   │   ├── session-detail.ts # Canonical ADR-0007 session & subagent assembler
│   │   ├── services.ts       # ObeliskHost, Query/Command services, FSEvents stream
│   │   ├── styles.ts         # Portable box/text tokens & NFC list row ID helpers
│   │   └── views/            # ObeliskApp, SessionsPane, SessionDetailPane,
│   │                         # MemoriesPane, SettingsSheet
│   └── hosts/
│       └── swiftui/          # Thin effect-swiftui@0.8.5 host adapter
│           ├── bridge.ts     # 12 defineNativeService channels + copyText normalization
│           └── entry.ts      # Dual-vocabulary host (["obelisk-ui", "swiftui"]) & mount
├── mac/                      # Swift 6 / macOS 15+ host package (Package.swift)
│   ├── Sources/
│   │   ├── ObeliskSQLiteCore/# Read-only libsqlite3 WAL actor, paths, build runner
│   │   └── ObeliskMac/       # EffectWindow, EffectSwiftUISurface, FSEventsWatcher,
│   │                         # NativeServices, Resources/{App.window.json,App.jsbundle}
│   └── scripts/
│       └── package-app.sh    # Builds, bundles, signs & smoke-verifies ObeliskMac.app
└── tests/                    # bun:sqlite + TestHost + custom Renderer.Host + node:vm QA
```

### 1. Platform-Free Application Layer (`src/app/`)
- **Dependencies**: Imports **only** `effect` (`effect@4.2.1`, `effect/ui`, `effect/Schema`, `effect/Stream`, `effect/reactivity`) and relative `./` or `../` modules.
- **Zero host coupling**: `tsconfig.app.json` compiles `src/app/**/*.ts` with `"lib": ["ES2022"]` and `"types": []` (zero DOM, `node:*`, `bun:*`, or `effect-swiftui` types).
- **Pure prop vocabulary**: `PortableElements` (`PORTABLE_VOCABULARY_NAME = "obelisk-ui"`, `Host: never`) models native controls (`stack`, `row`, `zStack`, `scroll`, `list`, `disclosureGroup`, `sheet`, `button`, `label`, `labeledContent`, `symbolLabel`, `symbolImage`, `markdown`, `textField`, `checkbox`, `progress`, `divider`, `spacer`) using `.prop(...)` exclusively — zero `.attr(...)` calls and zero `"custom:*"` tags.
- **Four Stage 1 screens**:
  1. **Sessions Catalogue (`SessionsPane`)**: Multi-provider session list (`COALESCE(ended_at, started_at) DESC, id DESC`), FTS5 search with safe quoted-token fallback and evidence snippets, provider/project facet filters, and quiet-session toggle.
  2. **Canonical Session Detail (`SessionDetailPane`)**: Pure structural ADR-0007 timeline (zero provider branching, zero message-text tag heuristics) with folded `:think` reasoning disclosures, `old_string`/`new_string` structured diffs, unified `*** Begin Patch` diffs, tool input/output disclosures, workflow cards, and inline `GetSubagentDetail` expansion.
  3. **Memories (`MemoriesPane`)**: Stage 1 sync-ready contract inspector (`id`, `body`, `updated_at`, `deleted_at`, `deleted_reason`) supporting both 13-column sync-ready and stock 11-column `memories` schemas, safe root-scoped markdown file fallback (`GetMemoryBody`), archived tombstone toggle, and one-click jump back to the source session.
  4. **Settings & Diagnostics (`SettingsSheet`)**: Storage layout precedence (`OBELISK_HOME` -> `~/.obelisk` -> `OBELISK_USE_XDG=1`), resolved paths, read-only SQLite WAL pragma diagnostics, `.metadata_never_index` Spotlight guard toggle, and out-of-process `obelisk --build` trigger.

### 2. SwiftUI Bridge Adapter (`src/hosts/swiftui/`)
- Built on `effect-swiftui@0.8.5`.
- `bridge.ts` maps `ObeliskHost` onto 12 typed `defineNativeService` channels (`Obelisk.GetBootstrap`, `Obelisk.QueryCatalogue`, `Obelisk.QueryFacets`, `Obelisk.QuerySessionRows`, `Obelisk.QuerySubagentRows`, `Obelisk.QueryMemories`, `Obelisk.ReadMemoryBody`, `Obelisk.WaitDatabaseChange`, `Obelisk.RevealPath`, `Obelisk.OpenFileRef`, `Obelisk.RunBuild`, `Obelisk.SetSpotlightExcluded`) plus write-only `copyText`, normalizing every payload to strict plain JSON (`null` instead of `undefined`, finite integers) for `encodeNativeJSON`.
- `entry.ts` wraps `makeHost(bridge)` with `elements: ["obelisk-ui", "swiftui"]` and mounts `ObeliskApp` onto `bridge.__suRoot` with scoped teardown (`__suOnClose` / `__suUnmount`).

### 3. Native Swift 6 macOS Host (`mac/`)
- `mac/Package.swift` targets Swift 6 (`swiftLanguageModes: [.v6]`, `.macOS(.v15)`) and pins [`tanvesh01/effect-swiftui`](https://github.com/tanvesh01/effect-swiftui) at revision `4514335b9ed819a30346ad6c6d38a8a409de3d58`.
- `ObeliskSQLiteCore` links system `libsqlite3` (`SQLite3` on macOS, `CSQLite3` pkg-config shim on Linux so SQLite core tests run cross-platform) and opens `obelisk.sqlite` strictly read-only (`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX`, `PRAGMA query_only = ON`) — never writing `__app_heartbeat__` or acquiring `writer.lock.sqlite`.
- `NativeServices.swift` enforces Finder reveal via `NSWorkspace.shared.activateFileViewerSelecting([fileURL])` (never `NSWorkspace.shared.open` on raw file paths) and restricts `OpenFileRef` to `realpath`-validated regular files inside session/memory roots opened only through allowlisted editor URL schemes (`vscode`, `vscode-insiders`, `cursor`, `windsurf`, `zed`).

---

## Cold-Start ("1/2 of Eye Blink") & Near-Zero Idle Memory Optimizations

- **Pre-JSC Window Frame (`App.window.json`)**: `EffectWindow` reads `Resources/App.window.json` (`1180x760`, min `860x540`) and presents the native macOS window frame immediately before JavaScriptCore evaluates the UI bundle.
- **Memory-Mapped Single-File Bundle (`.mappedIfSafe` `App.jsbundle`)**: `Bun.build` compiles `entry.ts` into a single minified production IIFE (`< 450 KB`) loaded via `Data(contentsOf: url, options: .mappedIfSafe)` so the kernel maps clean file-backed pages without heap copying.
- **Native `NSTableView` Lazy Cell Reuse (`h.list`)**: Sessions catalogue, session timeline, and memories list render through `h.list` with canonical NFC `rowIDs`, delegating row virtualization and cell recycling to SwiftUI `List` / AppKit `NSTableView`.
- **View Fragment Memoization (`h.lazy`)**: Session cards, memory cards, session summaries, and per-line diff rows use `Component.fragment` + `h.lazy(...)` so unchanged items skip virtual-tree diffing and JSC bridge calls.
- **Read-Only SQLite Clean Page Sharing & Background Purge**:
  - `ObeliskSQLiteActor` configures `PRAGMA cache_size = -4096` (4 MiB bounded private page cache) and `PRAGMA mmap_size = 67108864` (64 MiB read-only `mmap`), letting macOS share clean WAL/DB pages directly from the unified buffer cache.
  - Observers on `NSApplication.didResignActiveNotification` and `NSApplication.didHideNotification` finalize cached `sqlite3_stmt` handles and invoke `sqlite3_db_release_memory` as soon as the app backgrounds or hides.
- **Zero-Polling `FSEvents` Continuation Waiter (`0.0%` Idle CPU)**:
  - `FSEventsWatcher` subscribes to kernel file-system events on `obelisk.sqlite*` and `settings.json` (75 ms debounce, handling fresh installs and atomic inode replacements during rebuilds).
  - `Obelisk.WaitDatabaseChange` parks on a cancellable Swift `CheckedContinuation` consumed by Effect's `Stream.unfold` (`watchDatabaseChanges`), achieving live reactive UI refresh with zero polling timers.
- **Spotlight WAL Contention Guard (`.metadata_never_index`)**:
  - `Obelisk.SetSpotlightExcluded` manages `<data_dir>/.metadata_never_index` so macOS Spotlight (`mds_stores`) never scans or contends on active SQLite WAL frames.

---

## Development, Testing & Packaging Commands

Run TypeScript/Bun commands from `native/effectui/`:

```bash
# 1. Install dependencies
bun install

# 2. Strict typecheck (platform-free tsconfig.app.json + full tsconfig.json)
bun run typecheck

# 3. Run full test suite (SQLite FTS5/ADR-0007, memories/settings, custom Renderer.Host & node:vm App.jsbundle)
bun test

# 4. Build minified production App.jsbundle (< 450 KB) into mac/Sources/ObeliskMac/Resources/App.jsbundle
bun run build:bundle
```

Run Swift 6 build, test, and `.app` bundle packaging commands:

```bash
# 5. Run Swift tests (from native/effectui/mac; runs ObeliskSQLiteCoreTests on Linux & macOS, plus ObeliskMacTests on macOS 15+)
swift test

# 6. Build release macOS executable (macOS 15+ / Xcode 16+ Swift 6, from native/effectui/mac)
swift build -c release --product ObeliskMac

# 7. Package signed mac/dist/ObeliskMac.app and run --verify-smoke self-test (macOS 15+, from native/effectui/)
bash mac/scripts/package-app.sh
```
