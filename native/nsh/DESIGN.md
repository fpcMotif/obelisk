# Obelisk Native Shell (NSH) Design System & Motion Inventory

<!-- Copyright (C) 2026 tommy0103 and contributors. -->
<!-- SPDX-License-Identifier: AGPL-3.0-only -->

## Product Thesis & Brand Personality

Obelisk is explicit memory infrastructure for coding agents. Its Stage 1 macOS-first native
viewer (`native/nsh/`) is calm, exact, and auditable:

1. **Evidence before assertion:** every session summary, search snippet, tool call, diff, subagent,
   and durable memory links directly to canonical provenance (`uuid`, `session_id`, `jsonl_path`,
   `path`, `content_hash`).
2. **Human-readable by default, deep on demand:** thinking traces, system/meta records, tool JSON,
   and raw memory markdown stay tucked behind accessible native disclosures until requested.
3. **Zero provider branching (ADR 0007):** timeline assembly happens once in Rust from canonical
   SQLite rows without inspecting `source` or parsing message text for provider heuristics.
4. **Low-memory, fast first frame:** all SQLite WAL reads, FTS5 queries, diff extraction, and
   directory watching live in `ext/obelisk-store/` (`rusqlite` read-only WAL, `busy_timeout = 250`,
   `cache_size = -16000`, `temp_store = MEMORY`, bounded `mmap_size = 64 MiB`).

## Targets & Platform Fit

- **Primary target:** Desktop — macOS 14+ AppKit (`nsh run --target macos`, `nsh package --target macos`),
  plus optional GPUI embedding host (`nsh run --target gpui`) and Linux GTK 4.14+ (`--target linux`).
- **Secondary adaptation:** TUI (`--target tui`) via text labels in `ui/Icon` and semantic base
  controls (`Tabs`, `Select`, `Switch`, `Button`), and narrow viewports via responsive split fallback.

## Token System (`theme.json`)

- **Surfaces:** `background`, `card`, `popover`, `sidebar`, `surface-inset`, `surface-raised`, `surface-code`
- **Structure & focus:** `border`, `hairline`, `input`, `ring`
- **Typography & emphasis:** `foreground`, `muted-foreground`, `primary`, `primary-foreground`, `primary-tint`
- **Semantic audit states:** `status-ok` / `status-ok-tint`, `status-warn` / `status-warn-tint`,
  `status-info` / `status-info-tint`, `destructive` / `destructive-tint`, `diff-add` / `diff-add-fg`,
  `diff-del` / `diff-del-fg`
- **Concentric radii:** `radius-card` (10pt) > `radius` (8pt) > `radius-control` (6pt) > `radius-badge` (4pt)

Presentation code in `src/` and `App.tsx` never uses raw hex, RGB/HSL literals, or Tailwind palette
classes (`bg-zinc-*`, `text-blue-*`). Every color resolves through `theme.json` tokens.

## The `src/ui/` Component Layer

Every interactive control in `src/views/` imports strictly from `src/ui/` (never raw `nsh/base`),
and each `src/ui/` control wraps its corresponding `nsh/base` behavioral primitive:

| `src/ui/` Component | Wraps | Purpose |
| --- | --- | --- |
| `Icon` | `Canvas` (`Path2D` vector strokes) + TUI fallback | Single 24x24 stroke-2 vector icon family tinted by theme tokens |
| `Button`, `IconButton` | `nsh/base` `Button` | `primary`, `secondary`, `outline`, `ghost`, `danger`; `sm` (28pt) and `md` (32pt) |
| `SearchField`, `Field` | `nsh/base` `Input` | Labelled accessible text and search inputs with clear action |
| `Select` | `nsh/base` `Select` | Trigger-width desktop popup / mobile sheet with vector chevron icon |
| `Tabs`, `TabItem` | `nsh/base` `Tabs` & `Tab` | Top-level section navigation & Active/Archived memory filter with native spring indicator |
| `Switch` | `nsh/base` `Switch` | Styled track and thumb for immediate boolean settings |
| `Disclosure` | `nsh/base` `Collapsible` | Native height-spring reveal (`reveal`) for Thinking, Meta, Tool calls, and Raw source |
| `SplitPane`, `Pane` | `nsh/base` `ResizablePanelGroup` & `ResizablePanel` | Core-driven zero-JS-per-frame resizable master/detail panes |
| `Markdown` | `nsh/base` `TextView` | Native GFM markdown rendering with code copy button |
| `CodeDiff` | `nsh/base` `DiffView` | Virtualized native unified/split diff for Edit & patch tool evidence |
| `WindowChrome` | `nsh/base` `TitleBar` | Hidden-system-bar desktop chrome clearing macOS traffic lights & GTK controls |
| `Badge`, `Surface`, `EmptyState`, `Separator`, `KeyValueRow` | `View` / `Text` | Consistent structural density and aligned metadata lanes |

## Motion Tokens (`src/ui/motion.ts`)

| Token | Value | Usage |
| --- | --- | --- |
| `instant` | `120ms` (`duration-100`) | Hover washes, subtle border/color feedback |
| `fast` | `180ms` (`duration-150`) | Press scale (`0.97` buttons, `0.95` icon buttons), switch thumb travel |
| `base` | `240ms` (`duration-200`) | Active tab/segment indicator travel, chevron rotation, popup exit |
| `slow` | `320ms` (`duration-300`) | Select popup entrance, disclosure spring reveal |

## Required Motion Inventory

### 1. App Shell & `WindowChrome` (`App.tsx`)

| State Change | Tool & Tokens | Reduced Motion Behavior |
| --- | --- | --- |
| Primary section change (`Sessions` / `Memories` / `Settings`) | `nsh/base` `Tabs` `indicatorClass` native `spring_move` across tab bar | Indicator jumps immediately in 1 frame |
| Nav & toolbar buttons hover / press | CSS transition `instant` hover wash (`hover:bg-accent`), `fast` press scale `active:scale-[0.97]` | `motion-reduce:transition-none motion-reduce:active:scale-100` |
| Live WAL watcher indicator pulse on DB refresh | Status badge tint transition `base` (`status-ok-tint` -> `muted`) | Static "Live" status badge without transition |
| Master-detail split resize | Native `ResizablePanelGroup` core frame tracking (0ms lag, no easing delay) | Identical 1:1 pointer tracking |

### 2. Sessions Catalogue (`src/views/SessionsPane.tsx`)

| State Change | Tool & Tokens | Reduced Motion Behavior |
| --- | --- | --- |
| Search input focus & clear button | Border ring transition `instant`; clear IconButton press `0.95` `fast` | Instant ring & opacity swap |
| Source & Project `Select` popup open / close | `popupStartingClass="opacity-0 -translate-y-1"` / `popupEndingClass="opacity-0"` `fast` ease-out | Instant popup show/hide |
| Catalogue row hover / press / selected | Full-row wash `hover:bg-accent/60` (`instant`), `active:bg-accent` (no row scale), selected left bar + `bg-primary-tint` | Instant background change |
| Sort direction & Quiet sessions toggle | Button state wash `fast` + icon swap | Instant state change |
| Virtualized `<List>` scrolling & FTS result arrival | Native scroll physics; no stagger delay on dense search results so FTS hits appear in <1 frame | No motion (dense data scanning rule) |

### 3. Session Detail Timeline (`src/views/SessionTimelinePane.tsx`)

| State Change | Tool & Tokens | Reduced Motion Behavior |
| --- | --- | --- |
| Opening a session from catalogue | Immediate virtualized `<List>` mount keeping reader position deterministic | Immediate mount |
| Thinking / System Meta / Skill / Tool Call expand & collapse | `nsh/base` `Collapsible` with `reveal` native spring + chevron `rotate-90` transition `fast` | Native `Collapsible` disables spring automatically under reduced motion; chevron snaps |
| Diff layout switch (`Unified` / `Split`) | `Tabs` pill indicator native spring `base` | Instant indicator move |
| Subagent conversation inspector open / back | Header breadcrumb & timeline swap with `LayoutAnimation` / clean view transition `fast` | Instant view switch |
| "Load full text" expansion on truncated evidence | Content updates in place without resetting list scroll offset | Instant text replacement |

### 4. Memories List & Sync-Ready Inspector (`src/views/MemoriesPane.tsx`)

| State Change | Tool & Tokens | Reduced Motion Behavior |
| --- | --- | --- |
| `Active` / `Archived` filter tabs | `nsh/base` `Tabs` native spring pill indicator | Instant tab highlight |
| Memory list row selection | `hover:bg-accent/60` (`instant`), `selected` `bg-primary-tint` | Instant highlight |
| Rendered Markdown vs Raw Body toggle | `Tabs` indicator spring; detail pane preserves scroll container | Instant toggle |
| "Open source session" provenance jump | Switches top-level `Tabs` to `Sessions` (spring indicator) and selects target session | Instant section switch |

### 5. Settings & Index Operations (`src/views/SettingsPane.tsx`)

| State Change | Tool & Tokens | Reduced Motion Behavior |
| --- | --- | --- |
| `.metadata_never_index` Spotlight shield `Switch` | `Switch` track color transition `fast`, thumb `translate-x-4` `transition-transform duration-150` | `motion-reduce:transition-none`, thumb snaps |
| Trigger `obelisk --build` running -> complete/error | Button `busy` / disabled state `fast`; build output `Disclosure` reveals natively on result arrival | Instant state & output reveal |
| Copy DB path action | Label/icon swap `Copy` -> `Copied` for 1.5s (`fast`) | Instant text confirmation |
