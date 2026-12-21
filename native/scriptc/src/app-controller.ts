// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { existsSync, realpathSync, statSync } from 'node:fs';
import {
  OB_BUILD_FAILED,
  OB_BUILD_IDLE,
  OB_BUILD_RUNNING,
  OB_BUILD_SUCCEEDED,
  OB_EVT_ACTION_JUMP,
  OB_EVT_ACTION_PRIMARY,
  OB_EVT_ACTION_SECONDARY,
  OB_EVT_BUILD_FINISHED,
  OB_EVT_FS_CHANGED,
  OB_EVT_MODE_CHANGED,
  OB_EVT_NONE,
  OB_EVT_PROJECT_CHANGED,
  OB_EVT_QUIT,
  OB_EVT_REFRESH,
  OB_EVT_SEARCH_CHANGED,
  OB_EVT_SIDEBAR_SELECTED,
  OB_EVT_SOURCE_CHANGED,
  OB_EVT_SUBAGENT_SELECTED,
  OB_EVT_TIMELINE_SELECTED,
  OB_EVT_TRIGGER_BUILD,
  OB_MODE_MEMORIES,
  OB_MODE_SESSIONS,
  OB_MODE_SETTINGS,
  fseventsConsumeDirty,
  fseventsStart,
  fseventsStop,
  getObeliskBuildStatus,
  sqliteClose,
  triggerObeliskBuild,
  uiInit,
  uiNextEvent,
  uiSetActions,
  uiSetDetailText,
  uiSetFilterOptions,
  uiSetMode,
  uiSetSearchText,
  uiSetStatus,
  uiSetSubagentOptions,
  uiShutdown,
  uiSidebarUpdate,
  uiTimelineUpdate,
} from './ffi.js';
import {
  ensureSpotlightNeverIndex,
  readSettingsSnapshot,
  resolveObeliskPaths,
} from './paths.js';
import {
  loadSessionDetailFromDb,
  loadSubagentDetailFromDb,
  queryMemories,
  queryProjects,
  querySessionAllowlistRoots,
  querySessionCatalogue,
  querySources,
  searchMessagesFts,
  tryOpenObeliskDbReadonly,
} from './db-queries.js';
import {
  formatMemoryDetailText,
  formatSessionTimeline,
  formatSettingsDetailText,
} from './diff-format.js';
import {
  revealTrustedPath,
  revealUntrustedReference,
} from './file-safety.js';
import type {
  AssembledSessionDetail,
  BuildStatusSnapshot,
  FormattedTimelineRow,
  FtsMessageHit,
  ObeliskPaths,
  SessionCatalogueResult,
  SessionMetadata,
  SettingsSnapshot,
  SyncReadyMemoryRecord,
} from './types.js';

const CATALOGUE_LIMIT = 250;
const SESSION_FTS_SNIPPET_LIMIT = 6;

interface SidebarItem {
  primary: string;
  secondary: string;
}

interface ViewerState {
  paths: ObeliskPaths;
  db: bigint;
  dbError: string | null;
  fseventsActive: boolean;

  mode: number;
  searchQuery: string;
  flashNotice: string;

  // Sessions mode state
  sourceValues: string[];
  sourceLabels: string[];
  selectedSourceValue: string;

  projectValues: string[];
  projectLabels: string[];
  selectedProjectValue: string;

  catalogue: SessionCatalogueResult;
  selectedSessionId: string | null;
  selectedSessionIdx: number;

  mainSessionDetail: AssembledSessionDetail | null;
  activeSessionDetail: AssembledSessionDetail | null;
  subagentIds: Array<string | null>;
  subagentLabels: string[];
  selectedSubagentId: string | null;
  selectedSubagentIdx: number;

  timelineRows: FormattedTimelineRow[];
  selectedTimelineUuid: string | null;
  selectedTimelineIdx: number;
  sessionFtsHits: FtsMessageHit[];

  // Memories mode state
  allMemories: SyncReadyMemoryRecord[];
  filteredMemories: SyncReadyMemoryRecord[];
  selectedMemoryId: string | null;
  selectedMemoryIdx: number;

  // Settings & build state
  settingsSnapshot: SettingsSnapshot;
  selectedSettingsIdx: number;
  buildStatus: BuildStatusSnapshot;
}

function sanitizeSingleLine(text: string): string {
  return text.replace(/[\r\n\t]+/g, ' ').trim();
}

function isMacAppBundlePath(candidate: string): boolean {
  const lower = candidate.toLowerCase();
  return lower.endsWith('.app') || lower.includes('.app/') || lower.includes('.app\\');
}

function formatBytes(bytes: number): string {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

function formatProjectLabel(project: string | null, projectPath: string | null): string {
  if (projectPath !== null && projectPath.trim().length > 0) {
    const cleaned = projectPath.trim().replace(/[\\/]+$/, '');
    const slashIdx = Math.max(cleaned.lastIndexOf('/'), cleaned.lastIndexOf('\\'));
    if (slashIdx >= 0 && slashIdx + 1 < cleaned.length) {
      return sanitizeSingleLine(cleaned.slice(slashIdx + 1));
    }
    return sanitizeSingleLine(cleaned);
  }
  if (project !== null && project.trim().length > 0) {
    const trimmed = project.trim();
    const stripped = trimmed.startsWith('-') ? trimmed.slice(1) : trimmed;
    return sanitizeSingleLine(stripped.length > 0 ? stripped : trimmed);
  }
  return '(no project)';
}

function formatBuildStateLabel(status: BuildStatusSnapshot): string {
  if (status.state === OB_BUILD_RUNNING) {
    return 'Running obelisk --build…';
  }
  if (status.state === OB_BUILD_SUCCEEDED) {
    return 'Last build succeeded (exit 0)';
  }
  if (status.state === OB_BUILD_FAILED) {
    return `Last build failed (exit ${status.exitCode})`;
  }
  return 'Idle';
}

function formatBuildOutputForSettings(status: BuildStatusSnapshot): string | undefined {
  if (status.state === OB_BUILD_IDLE && status.output.trim().length === 0) {
    return undefined;
  }
  const header = formatBuildStateLabel(status);
  const trimmedOutput = status.output.trim();
  if (trimmedOutput.length === 0) {
    return header;
  }
  return `${header}\n\n${trimmedOutput}`;
}

function withFlashStatus(baseStatus: string, flashNotice: string): string {
  if (flashNotice.length === 0) {
    return baseStatus;
  }
  return `${baseStatus}  ·  ${flashNotice}`;
}

function reopenDatabaseReadonly(state: ViewerState): void {
  sqliteClose(state.db);
  state.db = 0n;
  state.dbError = null;

  const opened = tryOpenObeliskDbReadonly(state.paths.dbPath);
  state.db = opened.db;
  state.dbError = opened.error;
  state.settingsSnapshot = readSettingsSnapshot(state.paths, state.db);

  if (state.settingsSnapshot.autoRefresh && !state.fseventsActive && existsSync(state.paths.dataDir)) {
    state.fseventsActive = fseventsStart([state.paths.dataDir]);
  }
}

function findStringIndex(items: string[], target: string): number {
  for (let i = 0; i < items.length; i += 1) {
    if (i >= 0 && i < items.length && items[i] === target) {
      return i;
    }
  }
  return -1;
}

function findSessionIndex(rows: SessionMetadata[], sessionId: string | null): number {
  if (sessionId === null) return -1;
  for (let i = 0; i < rows.length; i += 1) {
    if (i >= 0 && i < rows.length && rows[i].id === sessionId) {
      return i;
    }
  }
  return -1;
}

function findTimelineIndex(rows: FormattedTimelineRow[], uuid: string | null): number {
  if (uuid === null) return -1;
  for (let i = 0; i < rows.length; i += 1) {
    if (i >= 0 && i < rows.length && rows[i].uuid === uuid) {
      return i;
    }
  }
  return -1;
}

function findMemoryIndex(rows: SyncReadyMemoryRecord[], memoryId: string | null): number {
  if (memoryId === null) return -1;
  for (let i = 0; i < rows.length; i += 1) {
    if (i >= 0 && i < rows.length && rows[i].id === memoryId) {
      return i;
    }
  }
  return -1;
}

function formatSessionSidebarRow(sess: SessionMetadata): SidebarItem {
  const primary =
    sess.title !== null && sess.title.trim().length > 0
      ? sanitizeSingleLine(sess.title)
      : '(Untitled session)';

  const source = sanitizeSingleLine(sess.source.length > 0 ? sess.source : 'claude');
  const project = formatProjectLabel(sess.project, sess.project_path);
  const parts: string[] = [source, project];
  if (sess.git_branch !== null && sess.git_branch.trim().length > 0) {
    parts.push(sanitizeSingleLine(sess.git_branch));
  }
  const msgWord = sess.message_count === 1 ? 'msg' : 'msgs';
  parts.push(`${sess.message_count} ${msgWord}`);

  return {
    primary,
    secondary: parts.join(' · '),
  };
}

function formatFtsMatchesBanner(query: string, hits: FtsMessageHit[]): string {
  if (hits.length === 0) return '';
  const lines: string[] = [
    `=== Search Matches in Session ("${sanitizeSingleLine(query)}" — ${hits.length} top hit${hits.length === 1 ? '' : 's'}) ===`,
  ];
  for (let i = 0; i < hits.length; i += 1) {
    if (i >= 0 && i < hits.length) {
      const hit = hits[i];
      const role = hit.role !== null && hit.role.length > 0 ? hit.role : 'message';
      const ts = hit.timestamp !== null && hit.timestamp.length > 0 ? ` @ ${hit.timestamp}` : '';
      const snippet = sanitizeSingleLine(
        hit.snippet_text.length > 0 ? hit.snippet_text : (hit.text ?? ''),
      );
      lines.push(`  [${i + 1}] ${role}${ts}: ${snippet}`);
    }
  }
  lines.push('');
  return lines.join('\n');
}

function renderSelectedSessionInspector(state: ViewerState): void {
  const mainSess = state.mainSessionDetail !== null ? state.mainSessionDetail.session : null;

  let selRow: FormattedTimelineRow | null = null;
  if (state.selectedTimelineIdx >= 0 && state.selectedTimelineIdx < state.timelineRows.length) {
    selRow = state.timelineRows[state.selectedTimelineIdx];
  }

  let headerTitle = 'No session selected';
  let headerMeta = state.paths.dbPath;

  if (mainSess !== null) {
    const baseTitle =
      mainSess.title !== null && mainSess.title.trim().length > 0
        ? sanitizeSingleLine(mainSess.title)
        : mainSess.id;
    headerTitle =
      state.selectedSubagentId !== null
        ? `${baseTitle}  [Subagent: ${state.selectedSubagentId}]`
        : baseTitle;

    const metaParts: string[] = [
      mainSess.source.length > 0 ? mainSess.source : 'claude',
      formatProjectLabel(mainSess.project, mainSess.project_path),
    ];
    if (mainSess.git_branch !== null && mainSess.git_branch.trim().length > 0) {
      metaParts.push(sanitizeSingleLine(mainSess.git_branch));
    }
    if (mainSess.started_at !== null && mainSess.started_at.length > 0) {
      metaParts.push(mainSess.started_at);
    }
    metaParts.push(`${state.timelineRows.length} timeline row${state.timelineRows.length === 1 ? '' : 's'}`);
    if (state.searchQuery.trim().length > 0 && state.sessionFtsHits.length > 0) {
      const topSnippet = sanitizeSingleLine(state.sessionFtsHits[0].snippet_text);
      const clipped = topSnippet.length > 64 ? `${topSnippet.slice(0, 64)}…` : topSnippet;
      metaParts.push(`${state.sessionFtsHits.length} FTS match${state.sessionFtsHits.length === 1 ? '' : 'es'}: ${clipped}`);
    }
    headerMeta = metaParts.join(' · ');
  }

  const shownCount = state.catalogue.rows.length;
  const totalCount = state.catalogue.total;
  const baseStatus =
    state.db === 0n
      ? 'No database'
      : shownCount < totalCount
        ? `${shownCount} of ${totalCount} sessions`
        : `${shownCount} session${shownCount === 1 ? '' : 's'}`;
  uiSetStatus(withFlashStatus(baseStatus, state.flashNotice), headerTitle, headerMeta);

  if (state.db === 0n) {
    uiSetDetailText(
      [
        '=== Obelisk Database Not Found ===',
        '',
        `Expected read-only SQLite database at: ${state.paths.dbPath}`,
        state.dbError !== null ? `Reason: ${state.dbError}` : '',
        '',
        'Click "obelisk --build" in the toolbar (or switch to Settings) to build the index.',
        'Once built, Obelisk will open the database read-only and populate Sessions automatically.',
      ]
        .filter((line) => line.length > 0)
        .join('\n'),
    );
    uiSetActions(false, 'Reveal Transcript', false, 'Reveal Referenced File', false);
    return;
  }

  if (mainSess === null) {
    uiSetDetailText(
      state.searchQuery.trim().length > 0
        ? `No sessions matched "${state.searchQuery.trim()}".`
        : 'No indexed sessions found in obelisk.sqlite.',
    );
    uiSetActions(false, 'Reveal Transcript', false, 'Reveal Referenced File', false);
    return;
  }

  const ftsBanner =
    state.searchQuery.trim().length > 0
      ? formatFtsMatchesBanner(state.searchQuery.trim(), state.sessionFtsHits)
      : '';

  if (selRow !== null) {
    const detailBody = ftsBanner.length > 0 ? `${ftsBanner}\n${selRow.detailText}` : selRow.detailText;
    uiSetDetailText(detailBody);
  } else {
    const emptyMsg =
      state.selectedSubagentId !== null
        ? `Subagent '${state.selectedSubagentId}' has no visible transcript rows.`
        : 'This session has no visible transcript rows.';
    uiSetDetailText(ftsBanner.length > 0 ? `${ftsBanner}\n${emptyMsg}` : emptyMsg);
  }

  const hasTranscriptTarget =
    (mainSess.jsonl_path !== null && mainSess.jsonl_path.trim().length > 0) ||
    (mainSess.project_path !== null && mainSess.project_path.trim().length > 0);

  let canSecondary = false;
  let secondaryLabel = 'Reveal Referenced File';
  if (
    selRow !== null &&
    selRow.subagentId !== null &&
    selRow.subagentId.trim().length > 0 &&
    selRow.subagentId !== state.selectedSubagentId
  ) {
    canSecondary = true;
    secondaryLabel = 'Inspect Subagent';
  } else if (
    selRow !== null &&
    selRow.referencedPath !== null &&
    selRow.referencedPath.trim().length > 0
  ) {
    canSecondary = true;
    secondaryLabel = 'Reveal Referenced File';
  }

  uiSetActions(hasTranscriptTarget, 'Reveal Transcript', canSecondary, secondaryLabel, false);
}

function loadSelectedSessionAndTimeline(state: ViewerState): void {
  if (state.db === 0n || state.selectedSessionId === null) {
    state.mainSessionDetail = null;
    state.activeSessionDetail = null;
    state.subagentIds = [null];
    state.subagentLabels = ['Main Thread'];
    state.selectedSubagentId = null;
    state.selectedSubagentIdx = 0;
    state.timelineRows = [];
    state.selectedTimelineIdx = -1;
    state.selectedTimelineUuid = null;
    state.sessionFtsHits = [];
    uiSetSubagentOptions(state.subagentLabels, 0);
    uiTimelineUpdate([], -1);
    renderSelectedSessionInspector(state);
    return;
  }

  const mainDetail = loadSessionDetailFromDb(state.db, state.selectedSessionId);
  state.mainSessionDetail = mainDetail;

  const subIds: Array<string | null> = [null];
  const subLabels: string[] = ['Main Thread'];
  if (mainDetail !== null) {
    for (let i = 0; i < mainDetail.subagents.length; i += 1) {
      if (i >= 0 && i < mainDetail.subagents.length) {
        const sub = mainDetail.subagents[i];
        subIds.push(sub.agent_id);
        const typePrefix =
          sub.agent_type !== null && sub.agent_type.trim().length > 0
            ? `${sanitizeSingleLine(sub.agent_type)}: `
            : '';
        const desc =
          sub.description !== null && sub.description.trim().length > 0
            ? sanitizeSingleLine(sub.description)
            : sub.agent_id;
        subLabels.push(`${typePrefix}${desc}`);
      }
    }
  }

  if (state.selectedSubagentId !== null) {
    let foundSubIdx = -1;
    for (let i = 1; i < subIds.length; i += 1) {
      if (i >= 0 && i < subIds.length && subIds[i] === state.selectedSubagentId) {
        foundSubIdx = i;
        break;
      }
    }
    if (foundSubIdx < 0) {
      subIds.push(state.selectedSubagentId);
      subLabels.push(`Subagent: ${sanitizeSingleLine(state.selectedSubagentId)}`);
      foundSubIdx = subIds.length - 1;
    }
    state.selectedSubagentIdx = foundSubIdx;
  } else {
    state.selectedSubagentIdx = 0;
  }

  state.subagentIds = subIds;
  state.subagentLabels = subLabels;
  uiSetSubagentOptions(state.subagentLabels, state.selectedSubagentIdx);

  if (state.selectedSubagentIdx > 0 && state.selectedSubagentId !== null) {
    state.activeSessionDetail = loadSubagentDetailFromDb(state.db, state.selectedSubagentId);
  } else {
    state.activeSessionDetail = mainDetail;
  }

  const trimmedSearch = state.searchQuery.trim();
  if (trimmedSearch.length > 0) {
    state.sessionFtsHits = searchMessagesFts(state.db, trimmedSearch, {
      sessionId: state.selectedSessionId,
      limit: SESSION_FTS_SNIPPET_LIMIT,
    });
  } else {
    state.sessionFtsHits = [];
  }

  state.timelineRows =
    state.activeSessionDetail !== null ? formatSessionTimeline(state.activeSessionDetail) : [];

  let nextTimelineIdx = findTimelineIndex(state.timelineRows, state.selectedTimelineUuid);
  if (nextTimelineIdx < 0 && state.sessionFtsHits.length > 0) {
    for (let i = 0; i < state.sessionFtsHits.length; i += 1) {
      if (i >= 0 && i < state.sessionFtsHits.length) {
        const hitIdx = findTimelineIndex(state.timelineRows, state.sessionFtsHits[i].uuid);
        if (hitIdx >= 0) {
          nextTimelineIdx = hitIdx;
          break;
        }
      }
    }
  }
  if (nextTimelineIdx < 0 && state.timelineRows.length > 0) {
    nextTimelineIdx = 0;
  }

  state.selectedTimelineIdx = nextTimelineIdx;
  state.selectedTimelineUuid =
    nextTimelineIdx >= 0 && nextTimelineIdx < state.timelineRows.length
      ? state.timelineRows[nextTimelineIdx].uuid
      : null;

  uiTimelineUpdate(state.timelineRows, state.selectedTimelineIdx);
  renderSelectedSessionInspector(state);
}

function refreshSessionsMode(state: ViewerState, pinnedJumpSessionId: string | null): void {
  if (state.db === 0n) {
    state.sourceValues = ['all'];
    state.sourceLabels = ['All sources'];
    state.selectedSourceValue = 'all';
    state.projectValues = ['all'];
    state.projectLabels = ['All projects'];
    state.selectedProjectValue = 'all';
    state.catalogue = { rows: [], total: 0, quietTotal: 0 };
    state.selectedSessionId = null;
    state.selectedSessionIdx = -1;

    uiSetFilterOptions(state.sourceLabels, 0, state.projectLabels, 0);
    uiSidebarUpdate([], -1);
    loadSelectedSessionAndTimeline(state);
    return;
  }

  const sources = querySources(state.db);
  const srcVals: string[] = ['all'];
  const srcLabels: string[] = ['All sources'];
  for (let i = 0; i < sources.length; i += 1) {
    if (i >= 0 && i < sources.length) {
      const s = sources[i];
      srcVals.push(s.source);
      srcLabels.push(`${sanitizeSingleLine(s.source)} (${s.session_count})`);
    }
  }
  let srcIdx = findStringIndex(srcVals, state.selectedSourceValue);
  if (srcIdx < 0) {
    srcIdx = 0;
    state.selectedSourceValue = 'all';
  }
  state.sourceValues = srcVals;
  state.sourceLabels = srcLabels;

  const projects = queryProjects(
    state.db,
    state.selectedSourceValue === 'all' ? undefined : state.selectedSourceValue,
  );
  const projVals: string[] = ['all'];
  const projLabels: string[] = ['All projects'];
  for (let i = 0; i < projects.length; i += 1) {
    if (i >= 0 && i < projects.length) {
      const p = projects[i];
      projVals.push(p.project);
      const shortName = formatProjectLabel(p.project, p.project_path);
      projLabels.push(`${shortName} (${p.session_count})`);
    }
  }
  let projIdx = findStringIndex(projVals, state.selectedProjectValue);
  if (projIdx < 0) {
    projIdx = 0;
    state.selectedProjectValue = 'all';
  }
  state.projectValues = projVals;
  state.projectLabels = projLabels;

  uiSetFilterOptions(state.sourceLabels, srcIdx, state.projectLabels, projIdx);

  const trimmedSearch = state.searchQuery.trim();
  const cat = querySessionCatalogue(state.db, {
    limit: CATALOGUE_LIMIT,
    search: trimmedSearch.length > 0 ? trimmedSearch : undefined,
    source: state.selectedSourceValue === 'all' ? undefined : state.selectedSourceValue,
    project: state.selectedProjectValue === 'all' ? undefined : state.selectedProjectValue,
  });

  if (pinnedJumpSessionId !== null && findSessionIndex(cat.rows, pinnedJumpSessionId) < 0) {
    const jumpedDetail = loadSessionDetailFromDb(state.db, pinnedJumpSessionId);
    if (jumpedDetail !== null && jumpedDetail.session !== null) {
      cat.rows = [jumpedDetail.session, ...cat.rows];
    }
  }

  state.catalogue = cat;

  const prevSessionId = state.selectedSessionId;
  let nextIdx = findSessionIndex(cat.rows, state.selectedSessionId);
  if (nextIdx < 0 && cat.rows.length > 0) {
    nextIdx = 0;
  }

  state.selectedSessionIdx = nextIdx;
  state.selectedSessionId =
    nextIdx >= 0 && nextIdx < cat.rows.length ? cat.rows[nextIdx].id : null;

  if (state.selectedSessionId !== prevSessionId) {
    state.selectedSubagentId = null;
    state.selectedSubagentIdx = 0;
    if (pinnedJumpSessionId === null) {
      state.selectedTimelineUuid = null;
    }
  }

  const sidebarItems: SidebarItem[] = [];
  for (let i = 0; i < cat.rows.length; i += 1) {
    if (i >= 0 && i < cat.rows.length) {
      sidebarItems.push(formatSessionSidebarRow(cat.rows[i]));
    }
  }
  uiSidebarUpdate(sidebarItems, state.selectedSessionIdx);
  loadSelectedSessionAndTimeline(state);
}

function memoryMatchesQuery(mem: SyncReadyMemoryRecord, lowerNeedle: string): boolean {
  if (lowerNeedle.length === 0) return true;
  if (mem.id.toLowerCase().includes(lowerNeedle)) return true;
  if (mem.summary !== null && mem.summary.toLowerCase().includes(lowerNeedle)) return true;
  if (mem.body !== null && mem.body.toLowerCase().includes(lowerNeedle)) return true;
  if (mem.project !== null && mem.project.toLowerCase().includes(lowerNeedle)) return true;
  if (mem.session_title !== null && mem.session_title.toLowerCase().includes(lowerNeedle)) return true;
  if (mem.path !== null && mem.path.toLowerCase().includes(lowerNeedle)) return true;
  for (let i = 0; i < mem.anchors.length; i += 1) {
    if (i >= 0 && i < mem.anchors.length && mem.anchors[i].toLowerCase().includes(lowerNeedle)) {
      return true;
    }
  }
  return false;
}

function renderSelectedMemoryInspector(state: ViewerState): void {
  let selMem: SyncReadyMemoryRecord | null = null;
  if (state.selectedMemoryIdx >= 0 && state.selectedMemoryIdx < state.filteredMemories.length) {
    selMem = state.filteredMemories[state.selectedMemoryIdx];
  }

  let activeCount = 0;
  let archivedCount = 0;
  for (let i = 0; i < state.filteredMemories.length; i += 1) {
    if (i >= 0 && i < state.filteredMemories.length) {
      const m = state.filteredMemories[i];
      if (m.deleted_at !== null && m.deleted_at.length > 0) {
        archivedCount += 1;
      } else {
        activeCount += 1;
      }
    }
  }

  const baseStatus =
    state.db === 0n
      ? 'No database'
      : `${state.filteredMemories.length} memor${state.filteredMemories.length === 1 ? 'y' : 'ies'} (${activeCount} active, ${archivedCount} archived)`;

  if (state.db === 0n) {
    uiSetStatus(
      withFlashStatus(baseStatus, state.flashNotice),
      'Obelisk database not found',
      state.paths.dbPath,
    );
    uiSetDetailText(
      `Database not found at ${state.paths.dbPath}.\nRun "obelisk --build" to initialize the index.`,
    );
    uiSetActions(false, 'Reveal Memory File', false, '', false);
    return;
  }

  if (selMem === null) {
    uiSetStatus(
      withFlashStatus(baseStatus, state.flashNotice),
      'No memories',
      state.paths.dbPath,
    );
    uiSetDetailText(
      state.searchQuery.trim().length > 0
        ? `No memories matched "${state.searchQuery.trim()}".`
        : 'No attuned memories recorded in obelisk.sqlite.',
    );
    uiSetActions(false, 'Reveal Memory File', false, '', false);
    return;
  }

  const archivedTag = selMem.deleted_at !== null && selMem.deleted_at.length > 0 ? '[Archived] ' : '';
  const titleText =
    selMem.summary !== null && selMem.summary.trim().length > 0
      ? sanitizeSingleLine(selMem.summary)
      : selMem.id;
  const projText =
    selMem.project !== null && selMem.project.trim().length > 0
      ? formatProjectLabel(selMem.project, null)
      : '(global)';
  const updatedText = selMem.updated_at ?? selMem.created_at ?? 'unknown time';

  uiSetStatus(
    withFlashStatus(baseStatus, state.flashNotice),
    `${archivedTag}${titleText}`,
    `${projText} · updated ${updatedText} · body: ${selMem.body_source}`,
  );
  uiSetDetailText(formatMemoryDetailText(selMem));

  const canRevealFile =
    selMem.path !== null &&
    selMem.path.trim().length > 0 &&
    !isMacAppBundlePath(selMem.path) &&
    existsSync(selMem.path);
  const canJump = Boolean(selMem.session_id !== null && selMem.session_id.trim().length > 0);
  uiSetActions(canRevealFile, 'Reveal Memory File', false, '', canJump);
}

function refreshMemoriesMode(state: ViewerState): void {
  uiSetSubagentOptions(['Main Thread'], 0);
  uiTimelineUpdate([], -1);

  if (state.db === 0n) {
    state.allMemories = [];
    state.filteredMemories = [];
    state.selectedMemoryIdx = -1;
    state.selectedMemoryId = null;
    uiSidebarUpdate([], -1);
    renderSelectedMemoryInspector(state);
    return;
  }

  state.allMemories = queryMemories(state.db);
  const needle = state.searchQuery.trim().toLowerCase();
  const filtered: SyncReadyMemoryRecord[] = [];
  for (let i = 0; i < state.allMemories.length; i += 1) {
    if (i >= 0 && i < state.allMemories.length) {
      const mem = state.allMemories[i];
      if (memoryMatchesQuery(mem, needle)) {
        filtered.push(mem);
      }
    }
  }
  state.filteredMemories = filtered;

  let nextIdx = findMemoryIndex(filtered, state.selectedMemoryId);
  if (nextIdx < 0 && filtered.length > 0) {
    nextIdx = 0;
  }
  state.selectedMemoryIdx = nextIdx;
  state.selectedMemoryId =
    nextIdx >= 0 && nextIdx < filtered.length ? filtered[nextIdx].id : null;

  const sidebarItems: SidebarItem[] = [];
  for (let i = 0; i < filtered.length; i += 1) {
    if (i >= 0 && i < filtered.length) {
      const mem = filtered[i];
      const prefix = mem.deleted_at !== null && mem.deleted_at.length > 0 ? '[Archived] ' : '';
      const titlePart =
        mem.summary !== null && mem.summary.trim().length > 0
          ? sanitizeSingleLine(mem.summary)
          : mem.id;
      const projPart =
        mem.project !== null && mem.project.trim().length > 0
          ? formatProjectLabel(mem.project, null)
          : '(global)';
      const updatedPart = mem.updated_at ?? mem.created_at ?? 'unknown time';
      sidebarItems.push({
        primary: `${prefix}${titlePart}`,
        secondary: `${projPart} · ${updatedPart}`,
      });
    }
  }

  uiSidebarUpdate(sidebarItems, state.selectedMemoryIdx);
  renderSelectedMemoryInspector(state);
}

function refreshSettingsMode(state: ViewerState): void {
  state.settingsSnapshot = readSettingsSnapshot(state.paths, state.db);
  state.buildStatus = getObeliskBuildStatus();

  uiSetSubagentOptions(['Main Thread'], 0);
  uiTimelineUpdate([], -1);

  const snap = state.settingsSnapshot;
  const dbSecondary = snap.dbExists
    ? `${formatBytes(snap.dbSizeBytes)}${snap.walExists ? ` · WAL ${formatBytes(snap.walSizeBytes)}` : ' · WAL clean'}`
    : 'Not built yet';
  const spotlightSecondary = snap.spotlightExcluded
    ? 'Excluded (.metadata_never_index present)'
    : 'Not excluded yet';
  const rootsSecondary = `${snap.configuredRootsCount} configured root${snap.configuredRootsCount === 1 ? '' : 's'} · autoRefresh ${snap.autoRefresh ? 'on' : 'off'}`;
  const buildSecondary = formatBuildStateLabel(state.buildStatus);

  const sidebarItems: SidebarItem[] = [
    { primary: 'Database & WAL', secondary: dbSecondary },
    { primary: 'Spotlight Guard (.metadata_never_index)', secondary: spotlightSecondary },
    { primary: 'Provider Roots', secondary: rootsSecondary },
    { primary: 'Index Builder (obelisk --build)', secondary: buildSecondary },
  ];

  if (state.selectedSettingsIdx < 0 || state.selectedSettingsIdx >= sidebarItems.length) {
    state.selectedSettingsIdx = 0;
  }
  uiSidebarUpdate(sidebarItems, state.selectedSettingsIdx);

  const selectedSectionTitle =
    state.selectedSettingsIdx >= 0 && state.selectedSettingsIdx < sidebarItems.length
      ? sidebarItems[state.selectedSettingsIdx].primary
      : 'Settings';

  const baseStatus = `Layout: ${snap.paths.layout}`;
  uiSetStatus(
    withFlashStatus(baseStatus, state.flashNotice),
    `Obelisk Settings — ${selectedSectionTitle}`,
    snap.paths.dbPath,
  );

  const buildText = formatBuildOutputForSettings(state.buildStatus);
  uiSetDetailText(formatSettingsDetailText(snap, buildText));

  const canRevealDb = existsSync(snap.paths.dbPath) || existsSync(snap.paths.dataDir);
  uiSetActions(
    canRevealDb,
    'Reveal DB in Finder',
    true,
    'Ensure .metadata_never_index',
    false,
  );
}

function refreshActiveMode(state: ViewerState): void {
  try {
    if (state.mode === OB_MODE_MEMORIES) {
      refreshMemoriesMode(state);
    } else if (state.mode === OB_MODE_SETTINGS) {
      refreshSettingsMode(state);
    } else {
      refreshSessionsMode(state, null);
    }
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    state.flashNotice = `Query error: ${sanitizeSingleLine(msg)}`;
    uiSetStatus(state.flashNotice, 'Error loading data', state.paths.dbPath);
    uiSetDetailText(`Error while reading ${state.paths.dbPath}:\n\n${msg}`);
  }
}

function handlePrimaryAction(state: ViewerState): void {
  if (state.mode === OB_MODE_SESSIONS) {
    const sess = state.mainSessionDetail !== null ? state.mainSessionDetail.session : null;
    if (sess === null) return;

    const candidates: string[] = [];
    if (sess.jsonl_path !== null && sess.jsonl_path.trim().length > 0) {
      candidates.push(sess.jsonl_path.trim());
    }
    if (sess.project_path !== null && sess.project_path.trim().length > 0) {
      candidates.push(sess.project_path.trim());
    }

    for (let i = 0; i < candidates.length; i += 1) {
      if (i >= 0 && i < candidates.length) {
        const target = candidates[i];
        if (!isMacAppBundlePath(target) && existsSync(target)) {
          const ok = revealTrustedPath(target);
          state.flashNotice = ok ? `Revealed: ${target}` : `Could not reveal: ${target}`;
          renderSelectedSessionInspector(state);
          return;
        }
      }
    }
    state.flashNotice = 'Transcript path not found on disk';
    renderSelectedSessionInspector(state);
    return;
  }

  if (state.mode === OB_MODE_MEMORIES) {
    if (state.selectedMemoryIdx < 0 || state.selectedMemoryIdx >= state.filteredMemories.length) {
      return;
    }
    const mem = state.filteredMemories[state.selectedMemoryIdx];
    if (mem.path === null || mem.path.trim().length === 0) {
      state.flashNotice = 'Memory has no on-disk file path';
      renderSelectedMemoryInspector(state);
      return;
    }
    const rawPath = mem.path.trim();
    if (isMacAppBundlePath(rawPath) || !existsSync(rawPath)) {
      state.flashNotice = `Memory file unavailable: ${rawPath}`;
      renderSelectedMemoryInspector(state);
      return;
    }
    try {
      const real = realpathSync(rawPath);
      if (isMacAppBundlePath(real) || !statSync(real).isFile()) {
        state.flashNotice = 'Blocked: memory path is not a regular file';
      } else {
        const ok = revealTrustedPath(real);
        state.flashNotice = ok ? `Revealed: ${real}` : `Could not reveal: ${real}`;
      }
    } catch {
      // File disappeared or could not be stat'd between checks.
      state.flashNotice = `Could not resolve memory file: ${rawPath}`;
    }
    renderSelectedMemoryInspector(state);
    return;
  }

  if (state.mode === OB_MODE_SETTINGS) {
    const target = existsSync(state.paths.dbPath) ? state.paths.dbPath : state.paths.dataDir;
    if (!existsSync(target)) {
      state.flashNotice = `Data directory does not exist yet: ${state.paths.dataDir}`;
    } else {
      const ok = revealTrustedPath(target);
      state.flashNotice = ok ? `Revealed: ${target}` : `Could not reveal: ${target}`;
    }
    refreshSettingsMode(state);
  }
}

function handleSecondaryAction(state: ViewerState): void {
  if (state.mode === OB_MODE_SESSIONS) {
    if (state.selectedTimelineIdx < 0 || state.selectedTimelineIdx >= state.timelineRows.length) {
      return;
    }
    const row = state.timelineRows[state.selectedTimelineIdx];

    if (
      row.subagentId !== null &&
      row.subagentId.trim().length > 0 &&
      row.subagentId !== state.selectedSubagentId
    ) {
      state.selectedSubagentId = row.subagentId.trim();
      state.selectedTimelineUuid = null;
      state.flashNotice = `Inspecting subagent ${state.selectedSubagentId}`;
      loadSelectedSessionAndTimeline(state);
      return;
    }

    if (row.referencedPath !== null && row.referencedPath.trim().length > 0 && state.db !== 0n) {
      const sess = state.mainSessionDetail !== null ? state.mainSessionDetail.session : null;
      const allowlistRoots = sess !== null ? querySessionAllowlistRoots(state.db, sess.id) : [];
      const res = revealUntrustedReference({
        candidatePath: row.referencedPath,
        cwd: row.cwd,
        allowlistRoots,
      });
      if (!res.allowed) {
        state.flashNotice = `Blocked reference outside session allowlist: ${row.referencedPath}`;
      } else if (res.revealed) {
        state.flashNotice = `Revealed: ${res.resolvedPath ?? row.referencedPath}`;
      } else {
        state.flashNotice = `Could not reveal: ${res.resolvedPath ?? row.referencedPath}`;
      }
      renderSelectedSessionInspector(state);
    }
    return;
  }

  if (state.mode === OB_MODE_SETTINGS) {
    const ensured = ensureSpotlightNeverIndex(state.paths.dataDir);
    state.flashNotice = ensured
      ? 'Spotlight guard (.metadata_never_index) is active'
      : `Could not write .metadata_never_index (check that ${state.paths.dataDir} exists and is writable)`;
    refreshSettingsMode(state);
  }
}

function handleJumpFromMemoryToSession(state: ViewerState): void {
  if (state.mode !== OB_MODE_MEMORIES) return;
  if (state.selectedMemoryIdx < 0 || state.selectedMemoryIdx >= state.filteredMemories.length) {
    return;
  }
  const mem = state.filteredMemories[state.selectedMemoryIdx];
  if (mem.session_id === null || mem.session_id.trim().length === 0) {
    return;
  }

  const targetSessionId = mem.session_id.trim();
  state.mode = OB_MODE_SESSIONS;
  state.selectedSourceValue = 'all';
  state.selectedProjectValue = 'all';
  state.searchQuery = '';
  state.selectedSessionId = targetSessionId;
  state.selectedSubagentId = null;
  state.selectedSubagentIdx = 0;
  state.selectedTimelineUuid =
    mem.message_start !== null && mem.message_start.trim().length > 0
      ? mem.message_start.trim()
      : null;
  state.flashNotice = `Jumped from memory '${mem.id}' to session`;

  uiSetMode(OB_MODE_SESSIONS);
  uiSetSearchText('');
  refreshSessionsMode(state, targetSessionId);
}

function handleTriggerBuild(state: ViewerState): void {
  const obeliskHomeArg = state.paths.layout === 'custom' ? state.paths.dataDir : '';
  const triggered = triggerObeliskBuild(obeliskHomeArg);
  state.buildStatus = getObeliskBuildStatus();
  state.flashNotice = triggered
    ? 'Running obelisk --build…'
    : state.buildStatus.state === OB_BUILD_RUNNING
      ? 'obelisk --build is already running…'
      : 'Failed to launch obelisk --build (ensure `obelisk` is on PATH)';
  refreshActiveMode(state);
}

function handleBuildFinished(state: ViewerState): void {
  state.buildStatus = getObeliskBuildStatus();
  ensureSpotlightNeverIndex(state.paths.dataDir);
  reopenDatabaseReadonly(state);
  state.flashNotice =
    state.buildStatus.state === OB_BUILD_SUCCEEDED
      ? 'obelisk --build finished; index reloaded'
      : `obelisk --build failed (exit ${state.buildStatus.exitCode})`;
  refreshActiveMode(state);
}

export function runNativeViewer(): number {
  let paths: ObeliskPaths;
  try {
    paths = resolveObeliskPaths();
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    process.stderr.write(`obelisk-scriptc: ${msg}\n`);
    return 1;
  }

  ensureSpotlightNeverIndex(paths.dataDir);

  if (!uiInit('Obelisk', 1240, 820)) {
    process.stderr.write(
      'obelisk-scriptc: native AppKit GUI is unavailable in this environment. Use `obelisk-scriptc --headless <command>` (or `--help`) for headless verification and queries.\n',
    );
    return 1;
  }

  let initialDb = 0n;
  let state: ViewerState | null = null;

  try {
    const opened = tryOpenObeliskDbReadonly(paths.dbPath);
    initialDb = opened.db;

    const initialSettings = readSettingsSnapshot(paths, initialDb);
    let fseventsActive = false;
    if (initialSettings.autoRefresh && existsSync(paths.dataDir)) {
      fseventsActive = fseventsStart([paths.dataDir]);
    }

    state = {
      paths,
      db: initialDb,
      dbError: opened.error,
      fseventsActive,

      mode: OB_MODE_SESSIONS,
      searchQuery: '',
      flashNotice: '',

      sourceValues: ['all'],
      sourceLabels: ['All sources'],
      selectedSourceValue: 'all',

      projectValues: ['all'],
      projectLabels: ['All projects'],
      selectedProjectValue: 'all',

      catalogue: { rows: [], total: 0, quietTotal: 0 },
      selectedSessionId: null,
      selectedSessionIdx: -1,

      mainSessionDetail: null,
      activeSessionDetail: null,
      subagentIds: [null],
      subagentLabels: ['Main Thread'],
      selectedSubagentId: null,
      selectedSubagentIdx: 0,

      timelineRows: [],
      selectedTimelineUuid: null,
      selectedTimelineIdx: -1,
      sessionFtsHits: [],

      allMemories: [],
      filteredMemories: [],
      selectedMemoryId: null,
      selectedMemoryIdx: -1,

      settingsSnapshot: initialSettings,
      selectedSettingsIdx: 0,
      buildStatus: getObeliskBuildStatus(),
    };

    uiSetMode(OB_MODE_SESSIONS);
    refreshActiveMode(state);

    let running = true;
    while (running) {
      const waitMs = state.buildStatus.state === OB_BUILD_RUNNING ? 150 : -1;
      const ev = uiNextEvent(waitMs);

      switch (ev.kind) {
        case OB_EVT_QUIT:
          running = false;
          break;

        case OB_EVT_NONE: {
          if (state.buildStatus.state === OB_BUILD_RUNNING) {
            const latest = getObeliskBuildStatus();
            const outputChanged = latest.output !== state.buildStatus.output;
            const stateChanged = latest.state !== state.buildStatus.state;
            state.buildStatus = latest;
            if (stateChanged && latest.state !== OB_BUILD_RUNNING) {
              handleBuildFinished(state);
            } else if (outputChanged && state.mode === OB_MODE_SETTINGS) {
              refreshSettingsMode(state);
            }
          }
          if (fseventsConsumeDirty()) {
            reopenDatabaseReadonly(state);
            refreshActiveMode(state);
          }
          break;
        }

        case OB_EVT_MODE_CHANGED: {
          const nextMode =
            ev.arg === OB_MODE_MEMORIES
              ? OB_MODE_MEMORIES
              : ev.arg === OB_MODE_SETTINGS
                ? OB_MODE_SETTINGS
                : OB_MODE_SESSIONS;
          if (nextMode !== state.mode) {
            state.mode = nextMode;
            state.flashNotice = '';
            uiSetMode(state.mode);
            refreshActiveMode(state);
          }
          break;
        }

        case OB_EVT_SEARCH_CHANGED: {
          state.searchQuery = ev.text;
          state.flashNotice = '';
          refreshActiveMode(state);
          break;
        }

        case OB_EVT_SOURCE_CHANGED: {
          if (
            state.mode === OB_MODE_SESSIONS &&
            ev.arg >= 0 &&
            ev.arg < state.sourceValues.length
          ) {
            const nextSource = state.sourceValues[ev.arg];
            if (nextSource !== state.selectedSourceValue) {
              state.selectedSourceValue = nextSource;
              state.flashNotice = '';
              refreshSessionsMode(state, null);
            }
          }
          break;
        }

        case OB_EVT_PROJECT_CHANGED: {
          if (
            state.mode === OB_MODE_SESSIONS &&
            ev.arg >= 0 &&
            ev.arg < state.projectValues.length
          ) {
            const nextProject = state.projectValues[ev.arg];
            if (nextProject !== state.selectedProjectValue) {
              state.selectedProjectValue = nextProject;
              state.flashNotice = '';
              refreshSessionsMode(state, null);
            }
          }
          break;
        }

        case OB_EVT_SIDEBAR_SELECTED: {
          state.flashNotice = '';
          if (state.mode === OB_MODE_SESSIONS) {
            if (ev.arg >= 0 && ev.arg < state.catalogue.rows.length) {
              const row = state.catalogue.rows[ev.arg];
              state.selectedSessionIdx = ev.arg;
              if (row.id !== state.selectedSessionId) {
                state.selectedSessionId = row.id;
                state.selectedSubagentId = null;
                state.selectedSubagentIdx = 0;
                state.selectedTimelineUuid = null;
                loadSelectedSessionAndTimeline(state);
              }
            }
          } else if (state.mode === OB_MODE_MEMORIES) {
            if (ev.arg >= 0 && ev.arg < state.filteredMemories.length) {
              state.selectedMemoryIdx = ev.arg;
              state.selectedMemoryId = state.filteredMemories[ev.arg].id;
              renderSelectedMemoryInspector(state);
            }
          } else if (state.mode === OB_MODE_SETTINGS) {
            if (ev.arg >= 0 && ev.arg < 4) {
              state.selectedSettingsIdx = ev.arg;
              refreshSettingsMode(state);
            }
          }
          break;
        }

        case OB_EVT_TIMELINE_SELECTED: {
          if (
            state.mode === OB_MODE_SESSIONS &&
            ev.arg >= 0 &&
            ev.arg < state.timelineRows.length
          ) {
            state.flashNotice = '';
            state.selectedTimelineIdx = ev.arg;
            state.selectedTimelineUuid = state.timelineRows[ev.arg].uuid;
            renderSelectedSessionInspector(state);
          }
          break;
        }

        case OB_EVT_SUBAGENT_SELECTED: {
          if (
            state.mode === OB_MODE_SESSIONS &&
            ev.arg >= 0 &&
            ev.arg < state.subagentIds.length
          ) {
            const nextSubId = state.subagentIds[ev.arg];
            if (nextSubId !== state.selectedSubagentId) {
              state.flashNotice = '';
              state.selectedSubagentIdx = ev.arg;
              state.selectedSubagentId = nextSubId;
              state.selectedTimelineUuid = null;
              loadSelectedSessionAndTimeline(state);
            }
          }
          break;
        }

        case OB_EVT_ACTION_PRIMARY:
          handlePrimaryAction(state);
          break;

        case OB_EVT_ACTION_SECONDARY:
          handleSecondaryAction(state);
          break;

        case OB_EVT_ACTION_JUMP:
          handleJumpFromMemoryToSession(state);
          break;

        case OB_EVT_TRIGGER_BUILD:
          handleTriggerBuild(state);
          break;

        case OB_EVT_BUILD_FINISHED:
          handleBuildFinished(state);
          break;

        case OB_EVT_FS_CHANGED:
        case OB_EVT_REFRESH: {
          fseventsConsumeDirty();
          state.flashNotice = ev.kind === OB_EVT_REFRESH ? 'Refreshed read-only snapshot' : '';
          reopenDatabaseReadonly(state);
          refreshActiveMode(state);
          break;
        }

        default:
          break;
      }
    }

    return 0;
  } finally {
    fseventsStop();
    sqliteClose(state !== null ? state.db : initialDb);
    uiShutdown();
  }
}
