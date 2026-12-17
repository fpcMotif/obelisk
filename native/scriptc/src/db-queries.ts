// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { readFileSync, statSync } from 'node:fs';
import {
  sqliteBindInt,
  sqliteBindText,
  sqliteColumnDouble,
  sqliteColumnInt,
  sqliteColumnNullableInt,
  sqliteColumnNullableText,
  sqliteColumnText,
  sqliteFinalize,
  sqliteLastError,
  sqliteOpenReadonly,
  sqlitePragmaInt,
  sqlitePrepare,
  sqliteStep,
} from './ffi.js';
import { parseJsonStringArray } from './json-safe.js';
import { assembleSessionDetailFromRows } from './session-detail.js';
import type {
  AssembledSessionDetail,
  FtsMessageHit,
  ProjectSummary,
  RawMessageRow,
  RawSubagentRow,
  RawSummaryRow,
  RawToolCallRow,
  RawToolResultRow,
  RawWorkflowAgentRow,
  RawWorkflowRow,
  SessionCatalogueResult,
  SessionMetadata,
  SourceSummary,
  SyncReadyMemoryRecord,
} from './types.js';

type KnownTableName =
  | 'sessions'
  | 'messages'
  | 'messages_fts'
  | 'tool_calls'
  | 'tool_results'
  | 'subagents'
  | 'workflows'
  | 'workflow_agents'
  | 'summaries'
  | 'memories';

type SqlParam =
  | { kind: 'text'; value: string }
  | { kind: 'int'; value: number };

function textParam(value: string): SqlParam {
  return { kind: 'text', value };
}

function intParam(value: number): SqlParam {
  return { kind: 'int', value };
}

function bindParams(stmt: bigint, params: SqlParam[]): void {
  for (let i = 0; i < params.length; i += 1) {
    const param = params[i];
    if (param.kind === 'text') {
      sqliteBindText(stmt, i + 1, param.value);
    } else {
      sqliteBindInt(stmt, i + 1, param.value);
    }
  }
}

function prepareOrThrow(db: bigint, sql: string): bigint {
  const stmt = sqlitePrepare(db, sql);
  if (stmt === 0n) {
    throw new Error(`SQLite prepare failed: ${sqliteLastError()}`);
  }
  return stmt;
}

function stepOrThrow(stmt: bigint): boolean {
  const rc = sqliteStep(stmt);
  if (rc < 0) {
    throw new Error(`SQLite step failed (${rc}): ${sqliteLastError()}`);
  }
  return rc === 1;
}

function tableExists(db: bigint, tableName: KnownTableName): boolean {
  if (db === 0n) {
    return false;
  }
  const stmt = sqlitePrepare(
    db,
    "SELECT 1 FROM sqlite_master WHERE (type = 'table' OR type = 'view') AND name = ? LIMIT 1",
  );
  if (stmt === 0n) {
    return false;
  }
  try {
    sqliteBindText(stmt, 1, tableName);
    return sqliteStep(stmt) === 1;
  } finally {
    sqliteFinalize(stmt);
  }
}

function getTableColumnSet(db: bigint, tableName: KnownTableName): Set<string> {
  const cols = new Set<string>();
  if (db === 0n) {
    return cols;
  }
  // Allowlisted table name only; never interpolate external input into PRAGMA.
  const stmt = sqlitePrepare(db, `PRAGMA table_info(${tableName})`);
  if (stmt === 0n) {
    return cols;
  }
  try {
    while (sqliteStep(stmt) === 1) {
      const colName = sqliteColumnText(stmt, 1);
      if (colName.length > 0) {
        cols.add(colName);
      }
    }
  } finally {
    sqliteFinalize(stmt);
  }
  return cols;
}

function buildSafeFtsQuery(raw: string, separator: string): string {
  const tokenRegex =
    /[A-Za-z0-9\u00C0-\u024F\u0400-\u04FF\u4E00-\u9FFF\u3040-\u30FF\uAC00-\uD7AF]+/g;
  const matches = raw.match(tokenRegex);
  if (matches === null || matches.length === 0) {
    return '';
  }
  const quoted: string[] = [];
  const count = matches.length < 12 ? matches.length : 12;
  for (let i = 0; i < count; i += 1) {
    quoted.push(`"${matches[i]}"`);
  }
  return quoted.join(separator);
}

function readSessionMetadataRow(stmt: bigint): SessionMetadata {
  return {
    id: sqliteColumnText(stmt, 0),
    title: sqliteColumnNullableText(stmt, 1),
    project: sqliteColumnNullableText(stmt, 2),
    project_path: sqliteColumnNullableText(stmt, 3),
    started_at: sqliteColumnNullableText(stmt, 4),
    ended_at: sqliteColumnNullableText(stmt, 5),
    git_branch: sqliteColumnNullableText(stmt, 6),
    version: sqliteColumnNullableText(stmt, 7),
    message_count: sqliteColumnInt(stmt, 8),
    jsonl_path: sqliteColumnNullableText(stmt, 9),
    source: sqliteColumnText(stmt, 10, 'claude'),
    started_by: sqliteColumnNullableText(stmt, 11),
  };
}

function sessionSelectColumns(hasStartedBy: boolean): string {
  return [
    'id',
    'title',
    'project',
    'project_path',
    'started_at',
    'ended_at',
    'git_branch',
    'version',
    'COALESCE(message_count, 0) AS message_count',
    'jsonl_path',
    "COALESCE(source, 'claude') AS source",
    hasStartedBy ? 'started_by' : 'NULL AS started_by',
  ].join(', ');
}

export function tryOpenObeliskDbReadonly(dbPath: string): { db: bigint; error: string | null } {
  if (typeof dbPath !== 'string' || dbPath.trim().length === 0) {
    return { db: 0n, error: 'Database path must be a non-empty string' };
  }
  const db = sqliteOpenReadonly(dbPath);
  if (db === 0n) {
    const err = sqliteLastError();
    return {
      db: 0n,
      error: err.length > 0 ? err : `Unable to open SQLite database read-only at ${dbPath}`,
    };
  }
  return { db, error: null };
}

export function openObeliskDbReadonly(dbPath: string): bigint {
  const opened = tryOpenObeliskDbReadonly(dbPath);
  if (opened.db === 0n) {
    throw new Error(
      opened.error !== null
        ? opened.error
        : `Unable to open SQLite database read-only at ${dbPath}`,
    );
  }
  return opened.db;
}

export function readDbPragmas(db: bigint): {
  busy_timeout: number;
  cache_size: number;
  mmap_size: number;
  query_only: number;
} {
  if (db === 0n) {
    return {
      busy_timeout: 0,
      cache_size: 0,
      mmap_size: 0,
      query_only: 0,
    };
  }
  return {
    busy_timeout: sqlitePragmaInt(db, 'busy_timeout'),
    cache_size: sqlitePragmaInt(db, 'cache_size'),
    mmap_size: sqlitePragmaInt(db, 'mmap_size'),
    query_only: sqlitePragmaInt(db, 'query_only'),
  };
}

export function searchMessagesFts(
  db: bigint,
  query: string,
  opts?: {
    sessionId?: string;
    source?: string;
    project?: string;
    limit?: number;
    fallback?: 'and' | 'or';
  },
): FtsMessageHit[] {
  if (db === 0n || typeof query !== 'string' || query.trim().length === 0) {
    return [];
  }
  if (opts?.limit !== undefined && opts.limit <= 0) {
    return [];
  }
  if (!tableExists(db, 'messages_fts') || !tableExists(db, 'messages')) {
    return [];
  }

  const limit = opts?.limit !== undefined ? Math.trunc(opts.limit) : 50;
  const hasSessions = tableExists(db, 'sessions');

  const extraClauses: string[] = [];
  const extraParams: SqlParam[] = [];
  if (opts?.sessionId !== undefined && opts.sessionId.length > 0) {
    extraClauses.push('mf.session_id = ?');
    extraParams.push(textParam(opts.sessionId));
  }
  if (hasSessions && opts?.project !== undefined && opts.project.length > 0 && opts.project !== 'all') {
    extraClauses.push('s.project = ?');
    extraParams.push(textParam(opts.project));
  }
  if (opts?.source !== undefined && opts.source.length > 0 && opts.source !== 'all') {
    if (hasSessions) {
      extraClauses.push("COALESCE(m.source, s.source, 'claude') = ?");
    } else {
      extraClauses.push("COALESCE(m.source, 'claude') = ?");
    }
    extraParams.push(textParam(opts.source));
  }

  const extraWhere = extraClauses.length > 0 ? ` AND ${extraClauses.join(' AND ')}` : '';
  const joinSessions = hasSessions ? 'LEFT JOIN sessions s ON s.id = m.session_id' : '';
  const sourceCol = hasSessions
    ? "COALESCE(m.source, s.source, 'claude')"
    : "COALESCE(m.source, 'claude')";
  const titleCol = hasSessions ? 's.title' : 'NULL';
  const projectCol = hasSessions ? 's.project' : 'NULL';
  const startedCol = hasSessions ? 's.started_at' : 'NULL';

  const sql = `
    SELECT m.uuid,
           m.session_id,
           snippet(messages_fts, 2, '[', ']', '…', 24) AS snippet_text,
           m.text,
           m.content_type,
           COALESCE(m.is_meta, 0) AS is_meta,
           m.role,
           m.timestamp,
           m.model,
           m.cwd,
           COALESCE(m.visibility, 'visible') AS visibility,
           ${sourceCol} AS source,
           ${titleCol} AS session_title,
           ${projectCol} AS project,
           ${startedCol} AS started_at,
           rank
    FROM messages_fts mf
    JOIN messages m ON m.uuid = mf.uuid
    ${joinSessions}
    WHERE mf.text MATCH ?
      AND COALESCE(m.is_meta, 0) = 0
      AND COALESCE(m.visibility, 'visible') = 'visible'${extraWhere}
    ORDER BY rank
    LIMIT ?
  `;

  const runMatch = (matchExpr: string): { ok: boolean; hits: FtsMessageHit[] } => {
    const stmt = sqlitePrepare(db, sql);
    if (stmt === 0n) {
      return { ok: false, hits: [] };
    }
    try {
      const params: SqlParam[] = [textParam(matchExpr)];
      for (let i = 0; i < extraParams.length; i += 1) {
        params.push(extraParams[i]);
      }
      params.push(intParam(limit));
      bindParams(stmt, params);

      const hits: FtsMessageHit[] = [];
      for (;;) {
        const rc = sqliteStep(stmt);
        if (rc < 0) {
          return { ok: false, hits: [] };
        }
        if (rc === 0) {
          break;
        }
        hits.push({
          uuid: sqliteColumnText(stmt, 0),
          session_id: sqliteColumnText(stmt, 1),
          snippet_text: sqliteColumnText(stmt, 2),
          text: sqliteColumnNullableText(stmt, 3),
          content_type: sqliteColumnNullableText(stmt, 4),
          is_meta: sqliteColumnInt(stmt, 5),
          role: sqliteColumnNullableText(stmt, 6),
          timestamp: sqliteColumnNullableText(stmt, 7),
          model: sqliteColumnNullableText(stmt, 8),
          cwd: sqliteColumnNullableText(stmt, 9),
          visibility: sqliteColumnText(stmt, 10, 'visible'),
          source: sqliteColumnText(stmt, 11, 'claude'),
          session_title: sqliteColumnNullableText(stmt, 12),
          project: sqliteColumnNullableText(stmt, 13),
          started_at: sqliteColumnNullableText(stmt, 14),
          rank: sqliteColumnDouble(stmt, 15),
        });
      }
      return { ok: true, hits };
    } finally {
      sqliteFinalize(stmt);
    }
  };

  let attempt = runMatch(query);
  if (!attempt.ok) {
    const safeAnd = buildSafeFtsQuery(query, ' ');
    if (safeAnd.length === 0) {
      return [];
    }
    attempt = runMatch(safeAnd);
    if (!attempt.ok) {
      return [];
    }
  }

  if (attempt.hits.length === 0 && opts?.fallback !== 'and') {
    const safeOr = buildSafeFtsQuery(query, ' OR ');
    if (safeOr.length > 0 && safeOr !== query) {
      const orAttempt = runMatch(safeOr);
      if (orAttempt.ok) {
        return orAttempt.hits;
      }
    }
  }

  return attempt.hits;
}

function queryCount(db: bigint, whereClause: string, params: SqlParam[]): number {
  const sql = `SELECT COUNT(*) FROM sessions${whereClause.length > 0 ? ` WHERE ${whereClause}` : ''}`;
  const stmt = prepareOrThrow(db, sql);
  try {
    bindParams(stmt, params);
    if (stepOrThrow(stmt)) {
      return sqliteColumnInt(stmt, 0);
    }
    return 0;
  } finally {
    sqliteFinalize(stmt);
  }
}

export function querySessionCatalogue(
  db: bigint,
  opts?: {
    source?: string;
    project?: string;
    search?: string;
    quiet?: boolean;
    limit?: number;
    offset?: number;
    descending?: boolean;
  },
): SessionCatalogueResult {
  if (db === 0n || !tableExists(db, 'sessions')) {
    return { rows: [], total: 0, quietTotal: 0 };
  }

  const baseClauses: string[] = [];
  const baseParams: SqlParam[] = [];

  if (opts?.source !== undefined && opts.source.length > 0 && opts.source !== 'all') {
    baseClauses.push("COALESCE(source, 'claude') = ?");
    baseParams.push(textParam(opts.source));
  }
  if (opts?.project !== undefined && opts.project.length > 0 && opts.project !== 'all') {
    baseClauses.push('project = ?');
    baseParams.push(textParam(opts.project));
  }

  const rawSearch = opts?.search !== undefined ? opts.search.trim() : '';
  if (rawSearch.length > 0) {
    const lowerSearch = rawSearch.toLowerCase();
    const ftsHits = searchMessagesFts(db, rawSearch, {
      source: opts?.source,
      project: opts?.project,
      limit: 250,
    });
    const ftsSessionIds: string[] = [];
    const seenIds = new Set<string>();
    for (let i = 0; i < ftsHits.length; i += 1) {
      const sid = ftsHits[i].session_id;
      if (sid.length > 0 && !seenIds.has(sid)) {
        seenIds.add(sid);
        ftsSessionIds.push(sid);
      }
    }
    if (ftsSessionIds.length > 0) {
      const placeholders: string[] = [];
      for (let i = 0; i < ftsSessionIds.length; i += 1) {
        placeholders.push('?');
      }
      baseClauses.push(
        `(catalogue_contains(title, project, git_branch, ?) = 1 OR id IN (${placeholders.join(', ')}))`,
      );
      baseParams.push(textParam(lowerSearch));
      for (let i = 0; i < ftsSessionIds.length; i += 1) {
        baseParams.push(textParam(ftsSessionIds[i]));
      }
    } else {
      baseClauses.push('catalogue_contains(title, project, git_branch, ?) = 1');
      baseParams.push(textParam(lowerSearch));
    }
  }

  const quietClauses: string[] = [...baseClauses, "(title IS NULL OR title = '')"];
  const quietTotal = queryCount(db, quietClauses.join(' AND '), baseParams);

  const activeClauses: string[] = [...baseClauses];
  let total: number;
  if (opts?.quiet === true) {
    activeClauses.push("(title IS NULL OR title = '')");
    total = quietTotal;
  } else if (opts?.quiet === false) {
    activeClauses.push("(title IS NOT NULL AND title != '')");
    total = queryCount(db, activeClauses.join(' AND '), baseParams);
  } else {
    total = queryCount(db, activeClauses.join(' AND '), baseParams);
  }

  if (opts?.limit !== undefined && opts.limit <= 0) {
    return { rows: [], total, quietTotal };
  }

  const limit = opts?.limit !== undefined ? Math.trunc(opts.limit) : 100;
  const offset = opts?.offset !== undefined && opts.offset > 0 ? Math.trunc(opts.offset) : 0;
  const direction = opts?.descending === false ? 'ASC' : 'DESC';
  const sessionCols = getTableColumnSet(db, 'sessions');
  const selectCols = sessionSelectColumns(sessionCols.has('started_by'));
  const whereSql = activeClauses.length > 0 ? ` WHERE ${activeClauses.join(' AND ')}` : '';
  const rowsSql = `
    SELECT ${selectCols}
    FROM sessions${whereSql}
    ORDER BY COALESCE(ended_at, started_at) ${direction}, id ${direction}
    LIMIT ? OFFSET ?
  `;

  const rowParams: SqlParam[] = [...baseParams, intParam(limit), intParam(offset)];
  const stmt = prepareOrThrow(db, rowsSql);
  try {
    bindParams(stmt, rowParams);
    const rows: SessionMetadata[] = [];
    while (stepOrThrow(stmt)) {
      rows.push(readSessionMetadataRow(stmt));
    }
    return { rows, total, quietTotal };
  } finally {
    sqliteFinalize(stmt);
  }
}

export function queryProjects(db: bigint, source?: string): ProjectSummary[] {
  if (db === 0n || !tableExists(db, 'sessions')) {
    return [];
  }
  const hasSourceFilter = source !== undefined && source.length > 0 && source !== 'all';
  const whereClause = hasSourceFilter
    ? "WHERE COALESCE(source, 'claude') = ? AND project IS NOT NULL AND project != ''"
    : "WHERE project IS NOT NULL AND project != ''";
  const sql = `
    SELECT project,
           project_path,
           COUNT(*) AS session_count,
           MAX(COALESCE(ended_at, started_at)) AS last_active
    FROM sessions
    ${whereClause}
    GROUP BY project
    ORDER BY last_active DESC, project ASC
  `;
  const stmt = prepareOrThrow(db, sql);
  try {
    if (hasSourceFilter && source !== undefined) {
      sqliteBindText(stmt, 1, source);
    }
    const projects: ProjectSummary[] = [];
    while (stepOrThrow(stmt)) {
      projects.push({
        project: sqliteColumnText(stmt, 0),
        project_path: sqliteColumnNullableText(stmt, 1),
        session_count: sqliteColumnInt(stmt, 2),
        last_active: sqliteColumnNullableText(stmt, 3),
      });
    }
    return projects;
  } finally {
    sqliteFinalize(stmt);
  }
}

export function querySources(db: bigint): SourceSummary[] {
  if (db === 0n || !tableExists(db, 'sessions')) {
    return [];
  }
  const sql = `
    SELECT COALESCE(source, 'claude') AS source,
           COUNT(*) AS session_count,
           MAX(COALESCE(ended_at, started_at)) AS last_session_at
    FROM sessions
    GROUP BY COALESCE(source, 'claude')
    ORDER BY last_session_at DESC, source ASC
  `;
  const stmt = prepareOrThrow(db, sql);
  try {
    const sources: SourceSummary[] = [];
    while (stepOrThrow(stmt)) {
      sources.push({
        source: sqliteColumnText(stmt, 0, 'claude'),
        session_count: sqliteColumnInt(stmt, 1),
        last_session_at: sqliteColumnNullableText(stmt, 2),
      });
    }
    return sources;
  } finally {
    sqliteFinalize(stmt);
  }
}

export function querySessionAllowlistRoots(db: bigint, sessionId: string): string[] {
  if (db === 0n || typeof sessionId !== 'string' || sessionId.trim().length === 0) {
    return [];
  }
  const roots: string[] = [];
  const seen = new Set<string>();
  const addRoot = (candidate: string | null): void => {
    if (candidate !== null && candidate.trim().length > 0 && !seen.has(candidate)) {
      seen.add(candidate);
      roots.push(candidate);
    }
  };

  if (tableExists(db, 'messages')) {
    const msgStmt = prepareOrThrow(
      db,
      `
      SELECT DISTINCT cwd
      FROM messages
      WHERE session_id = ?
        AND cwd IS NOT NULL
        AND cwd != ''
        AND COALESCE(visibility, 'visible') = 'visible'
      `,
    );
    try {
      sqliteBindText(msgStmt, 1, sessionId);
      while (stepOrThrow(msgStmt)) {
        addRoot(sqliteColumnNullableText(msgStmt, 0));
      }
    } finally {
      sqliteFinalize(msgStmt);
    }
  }

  if (tableExists(db, 'sessions')) {
    const sessStmt = prepareOrThrow(db, 'SELECT project_path FROM sessions WHERE id = ? LIMIT 1');
    try {
      sqliteBindText(sessStmt, 1, sessionId);
      if (stepOrThrow(sessStmt)) {
        addRoot(sqliteColumnNullableText(sessStmt, 0));
      }
    } finally {
      sqliteFinalize(sessStmt);
    }
  }

  return roots;
}

function readRawMessageRow(stmt: bigint): RawMessageRow {
  return {
    uuid: sqliteColumnText(stmt, 0),
    session_id: sqliteColumnText(stmt, 1),
    type: sqliteColumnNullableText(stmt, 2),
    parent_uuid: sqliteColumnNullableText(stmt, 3),
    timestamp: sqliteColumnNullableText(stmt, 4),
    role: sqliteColumnNullableText(stmt, 5),
    text: sqliteColumnNullableText(stmt, 6),
    content_type: sqliteColumnNullableText(stmt, 7),
    is_meta: sqliteColumnInt(stmt, 8),
    visibility: sqliteColumnNullableText(stmt, 9),
    model: sqliteColumnNullableText(stmt, 10),
    is_sidechain: sqliteColumnInt(stmt, 11),
    agent_id: sqliteColumnNullableText(stmt, 12),
    input_tokens: sqliteColumnNullableInt(stmt, 13),
    output_tokens: sqliteColumnNullableInt(stmt, 14),
    cwd: sqliteColumnNullableText(stmt, 15),
    skill: sqliteColumnNullableText(stmt, 16),
    turn_duration_ms: sqliteColumnNullableInt(stmt, 17),
    source: sqliteColumnNullableText(stmt, 18),
    harness_kind: sqliteColumnNullableText(stmt, 19),
  };
}

function readRawToolCallRow(stmt: bigint): RawToolCallRow {
  return {
    id: sqliteColumnText(stmt, 0),
    message_uuid: sqliteColumnText(stmt, 1),
    session_id: sqliteColumnText(stmt, 2),
    name: sqliteColumnNullableText(stmt, 3),
    presentation: sqliteColumnNullableText(stmt, 4),
    input_json: sqliteColumnNullableText(stmt, 5),
    file_path: sqliteColumnNullableText(stmt, 6),
  };
}

function readRawToolResultRow(stmt: bigint): RawToolResultRow {
  return {
    tool_use_id: sqliteColumnText(stmt, 0),
    message_uuid: sqliteColumnText(stmt, 1),
    session_id: sqliteColumnText(stmt, 2),
    content: sqliteColumnNullableText(stmt, 3),
    file_path: sqliteColumnNullableText(stmt, 4),
    is_error: sqliteColumnInt(stmt, 5),
  };
}

function readRawSubagentRow(stmt: bigint): RawSubagentRow {
  return {
    agent_id: sqliteColumnText(stmt, 0),
    session_id: sqliteColumnText(stmt, 1),
    parent_tool_use_id: sqliteColumnNullableText(stmt, 2),
    agent_type: sqliteColumnNullableText(stmt, 3),
    description: sqliteColumnNullableText(stmt, 4),
    duration_ms: sqliteColumnNullableInt(stmt, 5),
    total_tokens: sqliteColumnNullableInt(stmt, 6),
  };
}

function readRawWorkflowRow(stmt: bigint): RawWorkflowRow {
  return {
    run_id: sqliteColumnText(stmt, 0),
    session_id: sqliteColumnText(stmt, 1),
    parent_tool_use_id: sqliteColumnNullableText(stmt, 2),
    task_id: sqliteColumnNullableText(stmt, 3),
    script: sqliteColumnNullableText(stmt, 4),
    result_json: sqliteColumnNullableText(stmt, 5),
    timestamp: sqliteColumnNullableText(stmt, 6),
    agent_count: sqliteColumnNullableInt(stmt, 7),
    duration_ms: sqliteColumnNullableInt(stmt, 8),
    total_tokens: sqliteColumnNullableInt(stmt, 9),
    status: sqliteColumnNullableText(stmt, 10),
    workflow_name: sqliteColumnNullableText(stmt, 11),
  };
}

function readRawWorkflowAgentRow(stmt: bigint): RawWorkflowAgentRow {
  return {
    agent_id: sqliteColumnText(stmt, 0),
    run_id: sqliteColumnText(stmt, 1),
    session_id: sqliteColumnText(stmt, 2),
    agent_type: sqliteColumnNullableText(stmt, 3),
    description: sqliteColumnNullableText(stmt, 4),
    phase: sqliteColumnNullableText(stmt, 5),
    label: sqliteColumnNullableText(stmt, 6),
    model: sqliteColumnNullableText(stmt, 7),
    state: sqliteColumnNullableText(stmt, 8),
    duration_ms: sqliteColumnNullableInt(stmt, 9),
    tokens: sqliteColumnNullableInt(stmt, 10),
    tool_calls: sqliteColumnNullableInt(stmt, 11),
  };
}

export function loadSessionDetailFromDb(
  db: bigint,
  sessionId: string,
): AssembledSessionDetail | null {
  if (db === 0n || typeof sessionId !== 'string' || sessionId.trim().length === 0) {
    return null;
  }
  if (!tableExists(db, 'sessions')) {
    return null;
  }

  const sessionCols = getTableColumnSet(db, 'sessions');
  const selectSessionCols = sessionSelectColumns(sessionCols.has('started_by'));
  let session: SessionMetadata | null = null;
  const sessStmt = prepareOrThrow(
    db,
    `SELECT ${selectSessionCols} FROM sessions WHERE id = ? LIMIT 1`,
  );
  try {
    sqliteBindText(sessStmt, 1, sessionId);
    if (stepOrThrow(sessStmt)) {
      session = readSessionMetadataRow(sessStmt);
    }
  } finally {
    sqliteFinalize(sessStmt);
  }

  if (session === null) {
    return null;
  }

  const messages: RawMessageRow[] = [];
  if (tableExists(db, 'messages')) {
    const msgCols = getTableColumnSet(db, 'messages');
    const harnessExpr = msgCols.has('harness_kind') ? 'm.harness_kind' : 'NULL';
    const msgStmt = prepareOrThrow(
      db,
      `
      SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
             m.content_type, COALESCE(m.is_meta, 0), m.visibility, m.model,
             COALESCE(m.is_sidechain, 0), m.agent_id, m.input_tokens, m.output_tokens,
             m.cwd, m.skill, m.turn_duration_ms, m.source, ${harnessExpr}
      FROM messages m
      WHERE m.session_id = ?
        AND (m.agent_id IS NULL OR m.agent_id = '' OR m.agent_id = m.session_id)
        AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY m.timestamp, m.uuid
      `,
    );
    try {
      sqliteBindText(msgStmt, 1, sessionId);
      while (stepOrThrow(msgStmt)) {
        messages.push(readRawMessageRow(msgStmt));
      }
    } finally {
      sqliteFinalize(msgStmt);
    }
  }

  const toolCalls: RawToolCallRow[] = [];
  if (tableExists(db, 'tool_calls') && tableExists(db, 'messages')) {
    const tcStmt = prepareOrThrow(
      db,
      `
      SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation, tc.input_json, tc.file_path
      FROM messages m
      CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
      WHERE m.session_id = ?
        AND (m.agent_id IS NULL OR m.agent_id = '' OR m.agent_id = m.session_id)
        AND COALESCE(m.visibility, 'visible') = 'visible'
        AND tc.session_id = ?
      ORDER BY tc.rowid
      `,
    );
    try {
      sqliteBindText(tcStmt, 1, sessionId);
      sqliteBindText(tcStmt, 2, sessionId);
      while (stepOrThrow(tcStmt)) {
        toolCalls.push(readRawToolCallRow(tcStmt));
      }
    } finally {
      sqliteFinalize(tcStmt);
    }
  }

  const toolResults: RawToolResultRow[] = [];
  if (tableExists(db, 'tool_results') && tableExists(db, 'messages')) {
    const trStmt = prepareOrThrow(
      db,
      `
      SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content, tr.file_path, COALESCE(tr.is_error, 0)
      FROM messages m
      CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
      WHERE m.session_id = ?
        AND (m.agent_id IS NULL OR m.agent_id = '' OR m.agent_id = m.session_id)
        AND COALESCE(m.visibility, 'visible') = 'visible'
        AND tr.session_id = ?
      ORDER BY tr.rowid
      `,
    );
    try {
      sqliteBindText(trStmt, 1, sessionId);
      sqliteBindText(trStmt, 2, sessionId);
      while (stepOrThrow(trStmt)) {
        toolResults.push(readRawToolResultRow(trStmt));
      }
    } finally {
      sqliteFinalize(trStmt);
    }
  }

  const subagents: RawSubagentRow[] = [];
  if (tableExists(db, 'subagents')) {
    const saStmt = prepareOrThrow(
      db,
      `
      SELECT agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
      FROM subagents
      WHERE session_id = ?
      ORDER BY rowid
      `,
    );
    try {
      sqliteBindText(saStmt, 1, sessionId);
      while (stepOrThrow(saStmt)) {
        subagents.push(readRawSubagentRow(saStmt));
      }
    } finally {
      sqliteFinalize(saStmt);
    }
  }

  const workflows: RawWorkflowRow[] = [];
  if (tableExists(db, 'workflows')) {
    const wfCols = getTableColumnSet(db, 'workflows');
    const parentExpr = wfCols.has('parent_tool_use_id') ? 'parent_tool_use_id' : 'NULL';
    const wfStmt = prepareOrThrow(
      db,
      `
      SELECT run_id, session_id, ${parentExpr}, task_id, script, result_json, timestamp,
             agent_count, duration_ms, total_tokens, status, workflow_name
      FROM workflows
      WHERE session_id = ?
      ORDER BY rowid
      `,
    );
    try {
      sqliteBindText(wfStmt, 1, sessionId);
      while (stepOrThrow(wfStmt)) {
        workflows.push(readRawWorkflowRow(wfStmt));
      }
    } finally {
      sqliteFinalize(wfStmt);
    }
  }

  const workflowAgents: RawWorkflowAgentRow[] = [];
  if (workflows.length > 0 && tableExists(db, 'workflow_agents')) {
    const waStmt = prepareOrThrow(
      db,
      `
      SELECT agent_id, run_id, session_id, agent_type, description,
             phase, label, model, state, duration_ms, tokens, tool_calls
      FROM workflow_agents
      WHERE run_id IN (SELECT run_id FROM workflows WHERE session_id = ?)
      ORDER BY rowid
      `,
    );
    try {
      sqliteBindText(waStmt, 1, sessionId);
      while (stepOrThrow(waStmt)) {
        workflowAgents.push(readRawWorkflowAgentRow(waStmt));
      }
    } finally {
      sqliteFinalize(waStmt);
    }
  }

  const summaries: RawSummaryRow[] = [];
  if (tableExists(db, 'summaries')) {
    const sumCols = getTableColumnSet(db, 'summaries');
    const inTokExpr = sumCols.has('input_tokens') ? 'input_tokens' : 'NULL';
    const outTokExpr = sumCols.has('output_tokens') ? 'output_tokens' : 'NULL';
    const sumStmt = prepareOrThrow(
      db,
      `
      SELECT id, session_id, timestamp, source, content, visibility, ${inTokExpr}, ${outTokExpr}
      FROM summaries
      WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible'
      ORDER BY rowid
      `,
    );
    try {
      sqliteBindText(sumStmt, 1, sessionId);
      while (stepOrThrow(sumStmt)) {
        summaries.push({
          id: sqliteColumnText(sumStmt, 0),
          session_id: sqliteColumnText(sumStmt, 1),
          timestamp: sqliteColumnNullableText(sumStmt, 2),
          source: sqliteColumnNullableText(sumStmt, 3),
          content: sqliteColumnNullableText(sumStmt, 4),
          visibility: sqliteColumnNullableText(sumStmt, 5),
          input_tokens: sqliteColumnNullableInt(sumStmt, 6),
          output_tokens: sqliteColumnNullableInt(sumStmt, 7),
        });
      }
    } finally {
      sqliteFinalize(sumStmt);
    }
  }

  return assembleSessionDetailFromRows({
    session,
    messages,
    toolCalls,
    toolResults,
    subagents,
    workflows,
    workflowAgents,
    summaries,
  });
}

export function loadSubagentDetailFromDb(db: bigint, agentId: string): AssembledSessionDetail {
  if (db === 0n || typeof agentId !== 'string' || agentId.trim().length === 0) {
    return assembleSessionDetailFromRows({
      session: null,
      messages: [],
      toolCalls: [],
      toolResults: [],
      subagents: [],
      workflows: [],
      workflowAgents: [],
      summaries: [],
    });
  }

  const messages: RawMessageRow[] = [];
  if (tableExists(db, 'messages')) {
    const msgCols = getTableColumnSet(db, 'messages');
    const harnessExpr = msgCols.has('harness_kind') ? 'm.harness_kind' : 'NULL';
    const msgStmt = prepareOrThrow(
      db,
      `
      SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
             m.content_type, COALESCE(m.is_meta, 0), m.visibility, m.model,
             COALESCE(m.is_sidechain, 0), m.agent_id, m.input_tokens, m.output_tokens,
             m.cwd, m.skill, m.turn_duration_ms, m.source, ${harnessExpr}
      FROM messages m
      WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY m.timestamp, m.uuid
      `,
    );
    try {
      sqliteBindText(msgStmt, 1, agentId);
      while (stepOrThrow(msgStmt)) {
        messages.push(readRawMessageRow(msgStmt));
      }
    } finally {
      sqliteFinalize(msgStmt);
    }
  }

  const toolCalls: RawToolCallRow[] = [];
  if (tableExists(db, 'tool_calls') && tableExists(db, 'messages')) {
    const tcStmt = prepareOrThrow(
      db,
      `
      SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation, tc.input_json, tc.file_path
      FROM tool_calls tc
      JOIN messages m ON m.uuid = tc.message_uuid
      WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY tc.rowid
      `,
    );
    try {
      sqliteBindText(tcStmt, 1, agentId);
      while (stepOrThrow(tcStmt)) {
        toolCalls.push(readRawToolCallRow(tcStmt));
      }
    } finally {
      sqliteFinalize(tcStmt);
    }
  }

  const toolResults: RawToolResultRow[] = [];
  if (tableExists(db, 'tool_results') && tableExists(db, 'messages')) {
    const trStmt = prepareOrThrow(
      db,
      `
      SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content, tr.file_path, COALESCE(tr.is_error, 0)
      FROM tool_results tr
      JOIN messages m ON m.uuid = tr.message_uuid
      WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY tr.rowid
      `,
    );
    try {
      sqliteBindText(trStmt, 1, agentId);
      while (stepOrThrow(trStmt)) {
        toolResults.push(readRawToolResultRow(trStmt));
      }
    } finally {
      sqliteFinalize(trStmt);
    }
  }

  const subagents: RawSubagentRow[] = [];
  if (toolCalls.length > 0 && tableExists(db, 'subagents')) {
    const saStmt = prepareOrThrow(
      db,
      `
      SELECT agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
      FROM subagents
      WHERE parent_tool_use_id IN (
        SELECT tc.id
        FROM tool_calls tc
        JOIN messages m ON m.uuid = tc.message_uuid
        WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      )
      ORDER BY rowid
      `,
    );
    try {
      sqliteBindText(saStmt, 1, agentId);
      while (stepOrThrow(saStmt)) {
        subagents.push(readRawSubagentRow(saStmt));
      }
    } finally {
      sqliteFinalize(saStmt);
    }
  }

  const workflows: RawWorkflowRow[] = [];
  if (toolCalls.length > 0 && tableExists(db, 'workflows')) {
    const wfCols = getTableColumnSet(db, 'workflows');
    if (wfCols.has('parent_tool_use_id')) {
      const wfStmt = prepareOrThrow(
        db,
        `
        SELECT run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp,
               agent_count, duration_ms, total_tokens, status, workflow_name
        FROM workflows
        WHERE parent_tool_use_id IN (
          SELECT tc.id
          FROM tool_calls tc
          JOIN messages m ON m.uuid = tc.message_uuid
          WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
        )
        ORDER BY rowid
        `,
      );
      try {
        sqliteBindText(wfStmt, 1, agentId);
        while (stepOrThrow(wfStmt)) {
          workflows.push(readRawWorkflowRow(wfStmt));
        }
      } finally {
        sqliteFinalize(wfStmt);
      }
    }
  }

  const workflowAgents: RawWorkflowAgentRow[] = [];
  if (workflows.length > 0 && tableExists(db, 'workflow_agents')) {
    const runPlaceholders: string[] = [];
    const runParams: SqlParam[] = [];
    for (let i = 0; i < workflows.length; i += 1) {
      runPlaceholders.push('?');
      runParams.push(textParam(workflows[i].run_id));
    }
    const waStmt = prepareOrThrow(
      db,
      `
      SELECT agent_id, run_id, session_id, agent_type, description,
             phase, label, model, state, duration_ms, tokens, tool_calls
      FROM workflow_agents
      WHERE run_id IN (${runPlaceholders.join(', ')})
      ORDER BY rowid
      `,
    );
    try {
      bindParams(waStmt, runParams);
      while (stepOrThrow(waStmt)) {
        workflowAgents.push(readRawWorkflowAgentRow(waStmt));
      }
    } finally {
      sqliteFinalize(waStmt);
    }
  }

  return assembleSessionDetailFromRows({
    session: null,
    messages,
    toolCalls,
    toolResults,
    subagents,
    workflows,
    workflowAgents,
    summaries: [],
  });
}

function resolveMemoryBody(
  sqlBody: string | null,
  memoryPath: string | null,
): { body: string | null; bodySource: 'inline' | 'file' | 'missing' } {
  if (sqlBody !== null && sqlBody.length > 0) {
    return { body: sqlBody, bodySource: 'inline' };
  }
  if (memoryPath !== null && memoryPath.trim().length > 0) {
    try {
      const st = statSync(memoryPath);
      if (st.isFile()) {
        const content = readFileSync(memoryPath, 'utf8');
        return { body: content, bodySource: 'file' };
      }
    } catch {
      // Missing or unreadable memory markdown file degrades gracefully to 'missing'.
    }
  }
  return { body: null, bodySource: 'missing' };
}

export function queryMemories(db: bigint): SyncReadyMemoryRecord[] {
  if (db === 0n || !tableExists(db, 'memories')) {
    return [];
  }
  const cols = getTableColumnSet(db, 'memories');
  const hasBody = cols.has('body');
  const hasUpdatedAt = cols.has('updated_at');
  const hasDeletedAt = cols.has('deleted_at');
  const hasDeletedReason = cols.has('deleted_reason');
  const hasSessions = tableExists(db, 'sessions');

  const bodyExpr = hasBody ? 'm.body' : 'NULL';
  const deletedAtExpr = hasDeletedAt ? 'm.deleted_at' : 'NULL';
  const deletedReasonExpr = hasDeletedReason ? 'm.deleted_reason' : 'NULL';
  const updatedAtExpr = hasUpdatedAt
    ? hasDeletedAt
      ? 'COALESCE(m.updated_at, m.deleted_at, m.created_at)'
      : 'COALESCE(m.updated_at, m.created_at)'
    : hasDeletedAt
      ? 'COALESCE(m.deleted_at, m.created_at)'
      : 'm.created_at';
  const sessionJoin = hasSessions ? 'LEFT JOIN sessions s ON s.id = m.session_id' : '';
  const sessionTitleExpr = hasSessions ? 's.title' : 'NULL';

  const sql = `
    SELECT m.id,
           ${bodyExpr} AS body,
           ${updatedAtExpr} AS updated_at,
           ${deletedAtExpr} AS deleted_at,
           ${deletedReasonExpr} AS deleted_reason,
           m.session_id,
           ${sessionTitleExpr} AS session_title,
           m.project,
           m.message_start,
           m.message_end,
           m.path,
           m.anchors,
           m.summary,
           m.created_at
    FROM memories m
    ${sessionJoin}
    ORDER BY m.created_at DESC, m.id DESC
  `;

  const stmt = prepareOrThrow(db, sql);
  try {
    const records: SyncReadyMemoryRecord[] = [];
    while (stepOrThrow(stmt)) {
      const sqlBody = sqliteColumnNullableText(stmt, 1);
      const memPath = sqliteColumnNullableText(stmt, 10);
      const resolved = resolveMemoryBody(sqlBody, memPath);
      records.push({
        id: sqliteColumnText(stmt, 0),
        body: resolved.body,
        updated_at: sqliteColumnNullableText(stmt, 2),
        deleted_at: sqliteColumnNullableText(stmt, 3),
        deleted_reason: sqliteColumnNullableText(stmt, 4),
        session_id: sqliteColumnNullableText(stmt, 5),
        session_title: sqliteColumnNullableText(stmt, 6),
        project: sqliteColumnNullableText(stmt, 7),
        message_start: sqliteColumnNullableText(stmt, 8),
        message_end: sqliteColumnNullableText(stmt, 9),
        path: memPath,
        anchors: parseJsonStringArray(sqliteColumnNullableText(stmt, 11)),
        summary: sqliteColumnNullableText(stmt, 12),
        created_at: sqliteColumnNullableText(stmt, 13),
        body_source: resolved.bodySource,
      });
    }
    return records;
  } finally {
    sqliteFinalize(stmt);
  }
}
