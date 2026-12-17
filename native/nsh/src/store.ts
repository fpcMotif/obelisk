// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import {
  type Accessor,
  batch,
  computed,
  host,
  type InputRef,
  signal,
  Storage,
} from "nsh";
import {
  type BootstrapSnapshot,
  type BuildRunResult,
  type CatalogueQuery,
  type FullToolCallPayload,
  type MemoriesQuery,
  type MemoryRecordView,
  ObeliskStore,
  type ProjectSummary,
  type ResolvedPaths,
  type SessionCatalogueItem,
  type SessionCataloguePage,
  type SessionDetailView,
  type SessionHeaderView,
  type SessionSummaryView,
  type SettingsSnapshot,
  type SourceSummary,
  type SqlitePragmaReport,
  type StoreStats,
  type SubagentBadge,
  type SubagentDetailView,
  type TimelineMessageView,
  type ToolCallView,
  type ToolDiffPayload,
  type WatchEvent,
  type WorkflowAgentView,
  type WorkflowView,
} from "obelisk-store";

export type {
  BootstrapSnapshot,
  BuildRunResult,
  CatalogueQuery,
  FullToolCallPayload,
  MemoriesQuery,
  MemoryRecordView,
  ProjectSummary,
  ResolvedPaths,
  SessionCatalogueItem,
  SessionCataloguePage,
  SessionDetailView,
  SessionHeaderView,
  SessionSummaryView,
  SettingsSnapshot,
  SourceSummary,
  SqlitePragmaReport,
  StoreStats,
  SubagentBadge,
  SubagentDetailView,
  TimelineMessageView,
  ToolCallView,
  ToolDiffPayload,
  WatchEvent,
  WorkflowAgentView,
  WorkflowView,
};

export type AppSection = "sessions" | "memories" | "settings";
export type DiffLayoutMode = "unified" | "split";
export type MemoryTab = "active" | "archived";
export type MemoryViewMode = "rendered" | "raw";

const DIFF_LAYOUT_STORAGE_KEY = "obelisk.nsh.diffLayout";
const CATALOGUE_PAGE_LIMIT = 150;
const MEMORIES_PAGE_LIMIT = 200;

const EMPTY_STATS: StoreStats = {
  sessions: 0,
  titledSessions: 0,
  quietSessions: 0,
  messages: 0,
  memoriesActive: 0,
  memoriesArchived: 0,
};

const EMPTY_CATALOGUE: SessionCataloguePage = {
  rows: [],
  total: 0,
  quietTotal: 0,
  usedFts: false,
};

let activeStore: ObeliskStore | null = null;
let stopActiveWatcher: (() => void) | null = null;
let storeEpoch = 0;
let diffLayoutExplicitlySet = false;
let storageHydratedOnce = false;

const searchInputs: {
  sessions: InputRef | null;
  memories: InputRef | null;
} = {
  sessions: null,
  memories: null,
};

// --- Core reactive signals ---

const activeSectionSignal = signal<AppSection>("sessions");
const pathsSignal = signal<ResolvedPaths | null>(null);
const dbExistsSignal = signal<boolean>(false);
const metadataNeverIndexSignal = signal<boolean>(false);
const pragmasSignal = signal<SqlitePragmaReport | null>(null);
const statsSignal = signal<StoreStats>(EMPTY_STATS);
const sourcesSignal = signal<SourceSummary[]>([]);
const projectsSignal = signal<ProjectSummary[]>([]);

// Sessions catalogue & filters
const searchQuerySignal = signal<string>("");
const sourceFilterSignal = signal<string>("all");
const projectFilterSignal = signal<string>("all");
const includeQuietSignal = signal<boolean>(false);
const sortDescendingSignal = signal<boolean>(true);
const cataloguePageSignal = signal<SessionCataloguePage>(EMPTY_CATALOGUE);

// Session detail, subagent inspector & evidence expansion
const selectedSessionIdSignal = signal<string | null>(null);
const activeSessionDetailSignal = signal<SessionDetailView | null>(null);
const activeSubagentDetailSignal = signal<SubagentDetailView | null>(null);
const disclosuresSignal = signal<Record<string, boolean>>({});
const expandedMessageTextSignal = signal<Record<string, string>>({});
const expandedToolCallsSignal = signal<Record<string, FullToolCallPayload>>({});
const diffLayoutSignal = signal<DiffLayoutMode>("unified");

// Memories list & sync-ready detail inspector
const memoryTabSignal = signal<MemoryTab>("active");
const memoryQuerySignal = signal<string>("");
const memoryProjectSignal = signal<string>("all");
const memoriesListSignal = signal<MemoryRecordView[]>([]);
const selectedMemoryIdSignal = signal<string | null>(null);
const memoryViewModeSignal = signal<MemoryViewMode>("rendered");

// Settings, build runner & live WAL watcher diagnostics
const settingsSnapshotSignal = signal<SettingsSnapshot | null>(null);
const buildRunningSignal = signal<boolean>(false);
const lastBuildResultSignal = signal<BuildRunResult | null>(null);
const watchRevisionSignal = signal<number>(0);
const lastErrorSignal = signal<string | null>(null);

// --- Internal helpers ---

function formatStoreError(err: unknown): string {
  if (err instanceof Error && err.message) {
    return err.message;
  }
  return String(err);
}

function readDefaultHomeOverride(): string | null {
  const hostHome = host.params?.obeliskHome;
  if (typeof hostHome === "string" && hostHome.trim().length > 0) {
    return hostHome.trim();
  }
  const env = process.env;
  const testHome = env.OBELISK_NSH_TEST_HOME;
  if (testHome && testHome.trim().length > 0) {
    return testHome.trim();
  }
  const obeliskHome = env.OBELISK_HOME;
  if (obeliskHome && obeliskHome.trim().length > 0) {
    return obeliskHome.trim();
  }
  return null;
}

function readDefaultCliOverride(): string | null {
  const hostCli = host.params?.obeliskCli;
  if (typeof hostCli === "string" && hostCli.trim().length > 0) {
    return hostCli.trim();
  }
  const envCli = process.env.OBELISK_CLI;
  if (envCli && envCli.trim().length > 0) {
    return envCli.trim();
  }
  return null;
}

function normalizeFacetFilter(raw: string): string {
  const trimmed = raw.trim();
  return trimmed.length > 0 ? trimmed : "all";
}

function buildFallbackSettings(snap: BootstrapSnapshot): SettingsSnapshot {
  return {
    paths: snap.paths,
    dbExists: snap.dbExists,
    dbSizeBytes: 0,
    walSizeBytes: 0,
    metadataNeverIndex: snap.metadataNeverIndex,
    pragmas: snap.pragmas ?? null,
    stats: snap.stats,
    daemonHeartbeatAt: null,
    lastBuildAt: null,
    cliResolved: null,
  };
}

function currentCatalogueQuery(): CatalogueQuery {
  const query = searchQuerySignal().trim();
  const source = sourceFilterSignal();
  const project = projectFilterSignal();
  return {
    query: query.length > 0 ? query : null,
    source: source === "all" ? null : source,
    project: project === "all" ? null : project,
    includeQuiet: includeQuietSignal(),
    descending: sortDescendingSignal(),
    limit: CATALOGUE_PAGE_LIMIT,
    offset: 0,
  };
}

function currentMemoriesQuery(): MemoriesQuery {
  const query = memoryQuerySignal().trim();
  const project = memoryProjectSignal();
  const archived = memoryTabSignal() === "archived";
  return {
    query: query.length > 0 ? query : null,
    project: project === "all" ? null : project,
    includeDeleted: archived,
    onlyDeleted: archived,
    limit: MEMORIES_PAGE_LIMIT,
  };
}

function hydratePreferencesOnce(): void {
  if (storageHydratedOnce) return;
  storageHydratedOnce = true;
  void Storage.getItem(DIFF_LAYOUT_STORAGE_KEY)
    .then((saved) => {
      if (diffLayoutExplicitlySet) return;
      if (saved === "unified" || saved === "split") {
        diffLayoutSignal.set(saved);
      }
    })
    .catch(() => {
      // Persistent preference storage may be unavailable in headless sandboxes.
    });
}

function persistDiffLayout(mode: DiffLayoutMode): void {
  void Storage.setItem(DIFF_LAYOUT_STORAGE_KEY, mode).catch(() => {
    // Preference persistence is best-effort.
  });
}

function startLiveWatcher(store: ObeliskStore, epoch: number): void {
  void store
    .watch((event) => {
      if (epoch !== storeEpoch || activeStore !== store) return;
      watchRevisionSignal.set(event.revision);
      refreshAll();
    })
    .then((stop) => {
      if (epoch !== storeEpoch || activeStore !== store) {
        stop();
        return;
      }
      stopActiveWatcher = stop;
    })
    .catch((err: unknown) => {
      if (epoch !== storeEpoch || activeStore !== store) return;
      // Directory watching is best-effort on restricted filesystems.
      lastErrorSignal.set(formatStoreError(err));
    });
}

function queryCatalogueAndSyncSelection(
  store: ObeliskStore,
  preserveExistingSelection: boolean,
): void {
  const page = store.catalogue(currentCatalogueQuery());
  const currentSelected = selectedSessionIdSignal();
  let nextSelected = currentSelected;

  if (!preserveExistingSelection || !nextSelected) {
    nextSelected = page.rows.length > 0 ? page.rows[0].id : null;
  } else if (
    page.rows.length > 0 &&
    !page.rows.some((row) => row.id === nextSelected)
  ) {
    // Keep current selection if it still exists in the DB (e.g. while typing a filter),
    // unless it was deleted; verify via sessionDetail below.
    const existingDetail = store.sessionDetail(nextSelected);
    if (!existingDetail.session) {
      nextSelected = page.rows[0].id;
    }
  }

  const nextDetail = nextSelected ? store.sessionDetail(nextSelected) : null;
  const currentSub = activeSubagentDetailSignal();
  const nextSub =
    currentSub && nextSelected && currentSub.sessionId === nextSelected
      ? store.subagentDetail(nextSelected, currentSub.agentId)
      : null;

  batch(() => {
    cataloguePageSignal.set(page);
    selectedSessionIdSignal.set(nextSelected);
    activeSessionDetailSignal.set(nextDetail);
    activeSubagentDetailSignal.set(nextSub);
  });
}

function queryMemoriesAndSyncSelection(store: ObeliskStore): void {
  const list = store.memories(currentMemoriesQuery());
  const currentId = selectedMemoryIdSignal();
  const stillPresent = currentId !== null && list.some((m) => m.id === currentId);
  const nextId = stillPresent ? currentId : (list[0]?.id ?? null);

  batch(() => {
    memoriesListSignal.set(list);
    selectedMemoryIdSignal.set(nextId);
  });
}

// --- Store lifecycle ---

/**
 * Opens (or re-opens) the native `ObeliskStore`, populates first-frame state in
 * a single `bootstrap()` call (plus immediate first-session detail assembly),
 * and starts the zero-idle-CPU live WAL watcher.
 */
export function initStore(homeOverride?: string | null): ObeliskStore {
  storeEpoch += 1;
  const epoch = storeEpoch;

  if (stopActiveWatcher !== null) {
    try {
      stopActiveWatcher();
    } catch {
      // Previous watcher handle was already stopped.
    }
    stopActiveWatcher = null;
  }

  if (activeStore !== null) {
    try {
      activeStore.dispose();
    } catch {
      // Previous ObeliskStore instance was already disposed.
    }
    activeStore = null;
  }

  const resolvedHome =
    homeOverride !== undefined ? homeOverride : readDefaultHomeOverride();
  const store = new ObeliskStore(resolvedHome);
  activeStore = store;

  try {
    const snap = store.bootstrap();
    const firstSessionId =
      snap.initialCatalogue.rows.length > 0
        ? snap.initialCatalogue.rows[0].id
        : null;
    const firstDetail = firstSessionId
      ? store.sessionDetail(firstSessionId)
      : null;

    let initialSettings: SettingsSnapshot;
    try {
      initialSettings = store.settings();
    } catch {
      initialSettings = buildFallbackSettings(snap);
    }

    const initialMemories =
      snap.dbExists &&
      (snap.stats.memoriesActive > 0 || snap.stats.memoriesArchived > 0)
        ? store.memories(currentMemoriesQuery())
        : [];
    const firstMemoryId = initialMemories[0]?.id ?? null;

    batch(() => {
      pathsSignal.set(snap.paths);
      dbExistsSignal.set(snap.dbExists);
      metadataNeverIndexSignal.set(snap.metadataNeverIndex);
      pragmasSignal.set(snap.pragmas ?? null);
      statsSignal.set(snap.stats);
      sourcesSignal.set(snap.sources);
      projectsSignal.set(snap.projects);
      cataloguePageSignal.set(snap.initialCatalogue);
      selectedSessionIdSignal.set(firstSessionId);
      activeSessionDetailSignal.set(firstDetail);
      activeSubagentDetailSignal.set(null);
      memoriesListSignal.set(initialMemories);
      selectedMemoryIdSignal.set(firstMemoryId);
      settingsSnapshotSignal.set(initialSettings);
      lastErrorSignal.set(null);
    });
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }

  hydratePreferencesOnce();
  startLiveWatcher(store, epoch);
  return store;
}

/** Ensures the singleton `ObeliskStore` is initialized on first render or action. */
export function ensureStore(): ObeliskStore {
  if (activeStore !== null) {
    return activeStore;
  }
  return initStore();
}

/**
 * Resets all UI filters, disclosures, and cached payloads, pointing the store
 * at a freshly seeded `homeOverride` fixture directory for `App.test.tsx`.
 */
export function resetStoreForTest(homeOverride?: string | null): ObeliskStore {
  diffLayoutExplicitlySet = true;
  batch(() => {
    activeSectionSignal.set("sessions");
    searchQuerySignal.set("");
    sourceFilterSignal.set("all");
    projectFilterSignal.set("all");
    includeQuietSignal.set(false);
    sortDescendingSignal.set(true);
    disclosuresSignal.set({});
    expandedMessageTextSignal.set({});
    expandedToolCallsSignal.set({});
    diffLayoutSignal.set("unified");
    memoryTabSignal.set("active");
    memoryQuerySignal.set("");
    memoryProjectSignal.set("all");
    memoryViewModeSignal.set("rendered");
    buildRunningSignal.set(false);
    lastBuildResultSignal.set(null);
    watchRevisionSignal.set(0);
    lastErrorSignal.set(null);
  });
  return initStore(homeOverride);
}

// --- Read accessors ---

export const activeSection: Accessor<AppSection> = activeSectionSignal;
export const paths: Accessor<ResolvedPaths | null> = pathsSignal;
export const resolvedPaths: Accessor<ResolvedPaths | null> = pathsSignal;
export const dbExists: Accessor<boolean> = dbExistsSignal;
export const metadataNeverIndex: Accessor<boolean> = metadataNeverIndexSignal;
export const pragmas: Accessor<SqlitePragmaReport | null> = pragmasSignal;
export const stats: Accessor<StoreStats> = statsSignal;
export const sources: Accessor<SourceSummary[]> = sourcesSignal;
export const projects: Accessor<ProjectSummary[]> = projectsSignal;

export const searchQuery: Accessor<string> = searchQuerySignal;
export const sourceFilter: Accessor<string> = sourceFilterSignal;
export const projectFilter: Accessor<string> = projectFilterSignal;
export const includeQuiet: Accessor<boolean> = includeQuietSignal;
export const sortDescending: Accessor<boolean> = sortDescendingSignal;
export const cataloguePage: Accessor<SessionCataloguePage> = cataloguePageSignal;

export const hasActiveFilters: Accessor<boolean> = computed(
  () =>
    searchQuerySignal().trim().length > 0 ||
    sourceFilterSignal() !== "all" ||
    projectFilterSignal() !== "all" ||
    includeQuietSignal(),
);

export const selectedSessionId: Accessor<string | null> = selectedSessionIdSignal;
export const activeSessionDetail: Accessor<SessionDetailView | null> =
  activeSessionDetailSignal;
export const activeSubagentDetail: Accessor<SubagentDetailView | null> =
  activeSubagentDetailSignal;
export const expandedMessageText: Accessor<Record<string, string>> =
  expandedMessageTextSignal;
export const expandedToolCalls: Accessor<Record<string, FullToolCallPayload>> =
  expandedToolCallsSignal;
export const diffLayout: Accessor<DiffLayoutMode> = diffLayoutSignal;

export const memoryTab: Accessor<MemoryTab> = memoryTabSignal;
export const memoryQuery: Accessor<string> = memoryQuerySignal;
export const memoryProject: Accessor<string> = memoryProjectSignal;
export const memoriesList: Accessor<MemoryRecordView[]> = memoriesListSignal;
export const selectedMemoryId: Accessor<string | null> = selectedMemoryIdSignal;
export const memoryViewMode: Accessor<MemoryViewMode> = memoryViewModeSignal;

export const hasActiveMemoryFilters: Accessor<boolean> = computed(
  () =>
    memoryQuerySignal().trim().length > 0 || memoryProjectSignal() !== "all",
);

export const selectedMemory: Accessor<MemoryRecordView | null> = computed(() => {
  const list = memoriesListSignal();
  const id = selectedMemoryIdSignal();
  if (id !== null) {
    const matched = list.find((item) => item.id === id);
    if (matched) return matched;
  }
  return list[0] ?? null;
});

export const settingsSnapshot: Accessor<SettingsSnapshot | null> =
  settingsSnapshotSignal;
export const buildRunning: Accessor<boolean> = buildRunningSignal;
export const lastBuildResult: Accessor<BuildRunResult | null> =
  lastBuildResultSignal;
export const watchRevision: Accessor<number> = watchRevisionSignal;
export const lastError: Accessor<string | null> = lastErrorSignal;

// --- Actions ---

/** Switches top-level navigation (`sessions` | `memories` | `settings`) and refreshes target data. */
export function setActiveSection(section: AppSection): void {
  const store = ensureStore();
  activeSectionSignal.set(section);
  try {
    if (section === "memories") {
      queryMemoriesAndSyncSelection(store);
    } else if (section === "settings") {
      const snap = store.settings();
      batch(() => {
        settingsSnapshotSignal.set(snap);
        dbExistsSignal.set(snap.dbExists);
        metadataNeverIndexSignal.set(snap.metadataNeverIndex);
        pragmasSignal.set(snap.pragmas ?? null);
        statsSignal.set(snap.stats);
      });
    }
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Updates full-text (`messages_fts`) / session metadata search query and refreshes catalogue. */
export function setSearchQuery(query: string): void {
  const store = ensureStore();
  searchQuerySignal.set(query);
  try {
    queryCatalogueAndSyncSelection(store, false);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Filters catalogue by provider source (`"all"` or canonical source id) and refreshes project facets. */
export function setSourceFilter(source: string): void {
  const store = ensureStore();
  const normalized = normalizeFacetFilter(source);
  try {
    const nextProjects = store.projects(normalized === "all" ? null : normalized);
    const currentProject = projectFilterSignal();
    const projectStillAvailable =
      currentProject === "all" ||
      nextProjects.some((item) => item.project === currentProject);

    batch(() => {
      sourceFilterSignal.set(normalized);
      projectsSignal.set(nextProjects);
      if (!projectStillAvailable) {
        projectFilterSignal.set("all");
      }
    });
    queryCatalogueAndSyncSelection(store, false);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Filters catalogue by project slug (`"all"` or project name). */
export function setProjectFilter(project: string): void {
  const store = ensureStore();
  projectFilterSignal.set(normalizeFacetFilter(project));
  try {
    queryCatalogueAndSyncSelection(store, false);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Sets whether untitled ("quiet") sessions are shown in the Sessions catalogue. */
export function setIncludeQuiet(include: boolean): void {
  const store = ensureStore();
  includeQuietSignal.set(include);
  try {
    queryCatalogueAndSyncSelection(store, true);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Flips the untitled ("quiet") sessions toggle. */
export function toggleIncludeQuiet(): void {
  setIncludeQuiet(!includeQuietSignal());
}

/** Toggles newest-first vs oldest-first catalogue ordering. */
export function toggleSortDescending(): void {
  const store = ensureStore();
  sortDescendingSignal.update((prev) => !prev);
  try {
    queryCatalogueAndSyncSelection(store, true);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Resets all Sessions catalogue search and facet filters to their defaults. */
export function clearSessionFilters(): void {
  const store = ensureStore();
  try {
    const allProjects = store.projects(null);
    batch(() => {
      searchQuerySignal.set("");
      sourceFilterSignal.set("all");
      projectFilterSignal.set("all");
      includeQuietSignal.set(false);
      sortDescendingSignal.set(true);
      projectsSignal.set(allProjects);
    });
    queryCatalogueAndSyncSelection(store, true);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Selects a session by ID and assembles its canonical ADR-0007 timeline. */
export function selectSession(sessionId: string | null): void {
  const store = ensureStore();
  if (!sessionId) {
    batch(() => {
      selectedSessionIdSignal.set(null);
      activeSessionDetailSignal.set(null);
      activeSubagentDetailSignal.set(null);
    });
    return;
  }
  try {
    const detail = store.sessionDetail(sessionId);
    batch(() => {
      selectedSessionIdSignal.set(sessionId);
      activeSessionDetailSignal.set(detail);
      activeSubagentDetailSignal.set(null);
      lastErrorSignal.set(null);
    });
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Opens the subagent conversation timeline inspector for `agentId` inside the active session. */
export function openSubagent(agentId: string, sessionId?: string): void {
  const store = ensureStore();
  const targetSessionId = sessionId ?? selectedSessionIdSignal();
  if (!targetSessionId || !agentId) return;
  try {
    const detail = store.subagentDetail(targetSessionId, agentId);
    activeSubagentDetailSignal.set(detail);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Closes the subagent inspector and returns to the parent session timeline. */
export function closeSubagent(): void {
  activeSubagentDetailSignal.set(null);
}

/**
 * Keyed disclosure state reader safe for virtualized `<List>` cells
 * (avoids per-cell `signal()` state traveling across recycled rows).
 */
export function isDisclosed(key: string, defaultOpen: boolean = false): boolean {
  const current = disclosuresSignal()[key];
  return current !== undefined ? current : defaultOpen;
}

/** Flips the disclosure state for `key`. */
export function toggleDisclosure(key: string, defaultOpen: boolean = false): void {
  disclosuresSignal.update((prev) => {
    const current = prev[key] !== undefined ? prev[key] : defaultOpen;
    return { ...prev, [key]: !current };
  });
}

/** Explicitly sets the disclosure state for `key`. */
export function setDisclosure(key: string, open: boolean): void {
  disclosuresSignal.update((prev) => ({ ...prev, [key]: open }));
}

/** Fetches full untruncated message text by `uuid` on demand without resetting list scroll offset. */
export function loadFullMessageText(uuid: string): void {
  if (!uuid) return;
  const store = ensureStore();
  try {
    const fullText = store.messageFullText(uuid);
    if (fullText !== null) {
      expandedMessageTextSignal.update((prev) => ({
        ...prev,
        [uuid]: fullText,
      }));
    }
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Fetches full untruncated `inputJson` and `resultContent` for a tool call on demand. */
export function loadFullToolCall(callId: string, sessionId?: string): void {
  const targetSessionId =
    sessionId ??
    activeSubagentDetailSignal()?.sessionId ??
    selectedSessionIdSignal();
  if (!targetSessionId || !callId) return;
  const store = ensureStore();
  try {
    const payload = store.toolCallFull(targetSessionId, callId);
    if (payload !== null) {
      expandedToolCallsSignal.update((prev) => ({
        ...prev,
        [callId]: payload,
      }));
    }
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Sets preferred `CodeDiff` layout (`"unified"` | `"split"`) and persists it in `Storage`. */
export function setDiffLayout(layout: DiffLayoutMode): void {
  diffLayoutExplicitlySet = true;
  diffLayoutSignal.set(layout);
  persistDiffLayout(layout);
}

/** Toggles between `"unified"` and `"split"` diff layout. */
export function toggleDiffLayout(): void {
  setDiffLayout(diffLayoutSignal() === "unified" ? "split" : "unified");
}

/** Switches durable memories filter tab between `"active"` and `"archived"` (`deleted_at != null`). */
export function setMemoryTab(tab: MemoryTab): void {
  const store = ensureStore();
  memoryTabSignal.set(tab);
  try {
    queryMemoriesAndSyncSelection(store);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Updates full-text (`memories_fts`) / substring query for durable memories. */
export function setMemoryQuery(query: string): void {
  const store = ensureStore();
  memoryQuerySignal.set(query);
  try {
    queryMemoriesAndSyncSelection(store);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Filters durable memories by project slug (`"all"` or project name). */
export function setMemoryProject(project: string): void {
  const store = ensureStore();
  memoryProjectSignal.set(normalizeFacetFilter(project));
  try {
    queryMemoriesAndSyncSelection(store);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Resets memory search and project filters. */
export function clearMemoryFilters(): void {
  const store = ensureStore();
  batch(() => {
    memoryQuerySignal.set("");
    memoryProjectSignal.set("all");
  });
  try {
    queryMemoriesAndSyncSelection(store);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Selects a durable memory record by ID for the sync-ready detail inspector. */
export function selectMemory(id: string | null): void {
  selectedMemoryIdSignal.set(id);
}

/** Switches memory body inspector between `"rendered"` GFM Markdown and `"raw"` Markdown text. */
export function setMemoryViewMode(mode: MemoryViewMode): void {
  memoryViewModeSignal.set(mode);
}

/**
 * Navigates from a durable memory record (or session ID) straight to its
 * originating session timeline in the `Sessions` section.
 */
export function openMemorySourceSession(
  memoryOrSessionId: MemoryRecordView | string | null | undefined,
): void {
  if (!memoryOrSessionId) return;
  const sessionId =
    typeof memoryOrSessionId === "string"
      ? memoryOrSessionId.trim()
      : (memoryOrSessionId.sessionId?.trim() ?? "");
  if (!sessionId) return;
  const store = ensureStore();
  try {
    const detail = store.sessionDetail(sessionId);
    batch(() => {
      activeSectionSignal.set("sessions");
      selectedSessionIdSignal.set(sessionId);
      activeSessionDetailSignal.set(detail);
      activeSubagentDetailSignal.set(null);
      lastErrorSignal.set(null);
    });
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Toggles `<dataDir>/.metadata_never_index` macOS Spotlight WAL shield and updates diagnostics. */
export function toggleMetadataNeverIndex(explicitValue?: boolean): void {
  const store = ensureStore();
  const target =
    explicitValue !== undefined ? explicitValue : !metadataNeverIndexSignal();
  try {
    const applied = store.setMetadataNeverIndex(target);
    const updatedSettings = store.settings();
    batch(() => {
      metadataNeverIndexSignal.set(applied);
      settingsSnapshotSignal.set(updatedSettings);
      lastErrorSignal.set(null);
    });
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Runs `obelisk --build` off the UI thread and refreshes all store snapshots when finished. */
export async function triggerBuild(): Promise<BuildRunResult | null> {
  if (buildRunningSignal()) return null;
  const store = ensureStore();
  const epoch = storeEpoch;
  buildRunningSignal.set(true);
  try {
    const result = await store.triggerBuild(readDefaultCliOverride());
    if (epoch !== storeEpoch || activeStore !== store) {
      return result;
    }
    lastBuildResultSignal.set(result);
    if (!result.ok && !result.skipped && result.reason) {
      lastErrorSignal.set(result.reason);
    } else {
      lastErrorSignal.set(null);
    }
    refreshAll();
    return result;
  } catch (err: unknown) {
    if (epoch === storeEpoch) {
      lastErrorSignal.set(formatStoreError(err));
    }
    return null;
  } finally {
    if (epoch === storeEpoch) {
      buildRunningSignal.set(false);
    }
  }
}

/** Re-queries stats, sources, projects, catalogue, active session/subagent detail, memories, and settings. */
export function refreshAll(): void {
  const store = ensureStore();
  try {
    const latestSettings = store.settings();
    const latestSources = store.sources();
    const currentSource = sourceFilterSignal();
    const sourceValid =
      currentSource === "all" ||
      latestSources.some((item) => item.id === currentSource);
    const effectiveSource = sourceValid ? currentSource : "all";
    const latestProjects = store.projects(
      effectiveSource === "all" ? null : effectiveSource,
    );
    const currentProject = projectFilterSignal();
    const projectValid =
      currentProject === "all" ||
      latestProjects.some((item) => item.project === currentProject);

    batch(() => {
      pathsSignal.set(latestSettings.paths);
      dbExistsSignal.set(latestSettings.dbExists);
      metadataNeverIndexSignal.set(latestSettings.metadataNeverIndex);
      pragmasSignal.set(latestSettings.pragmas ?? null);
      statsSignal.set(latestSettings.stats);
      settingsSnapshotSignal.set(latestSettings);
      sourcesSignal.set(latestSources);
      projectsSignal.set(latestProjects);
      if (!sourceValid) {
        sourceFilterSignal.set("all");
      }
      if (!projectValid) {
        projectFilterSignal.set("all");
      }
    });

    queryCatalogueAndSyncSelection(store, true);
    queryMemoriesAndSyncSelection(store);
    lastErrorSignal.set(null);
  } catch (err: unknown) {
    lastErrorSignal.set(formatStoreError(err));
  }
}

/** Clears the latest store error banner message. */
export function clearError(): void {
  lastErrorSignal.set(null);
}

/** Registers a pane's `SearchField` `InputRef` for `mod+f` shortcut focus routing. */
export function registerSearchInput(
  section: "sessions" | "memories",
  ref: InputRef | null,
): void {
  searchInputs[section] = ref;
}

/** Focuses the search input of the active section (switching from Settings to Sessions if needed). */
export function focusActiveSearch(): void {
  const section = activeSectionSignal();
  if (section === "memories") {
    searchInputs.memories?.focus();
    return;
  }
  if (section === "settings") {
    setActiveSection("sessions");
  }
  searchInputs.sessions?.focus();
}
