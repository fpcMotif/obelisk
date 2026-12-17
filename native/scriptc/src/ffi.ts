// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type { BuildStatusSnapshot, UiEvent } from './types.js';

// Ambient signature-only FFI declarations bound by scriptc via ffi.json.
// Remember: scriptc requires direct calls to these identifiers (`ffi_*(...)`).
declare function ffi_sqlite_open_readonly(path: string): bigint;
declare function ffi_sqlite_close(db: bigint): void;
declare function ffi_sqlite_last_error(cb: (msg: string) => void): void;
declare function ffi_sqlite_pragma_int64(db: bigint, name: string): bigint;

declare function ffi_sqlite_prepare(db: bigint, sql: string): bigint;
declare function ffi_sqlite_bind_text(stmt: bigint, idx: number, val: string): number;
declare function ffi_sqlite_bind_int64(stmt: bigint, idx: number, val: bigint): number;
declare function ffi_sqlite_bind_null(stmt: bigint, idx: number): number;
declare function ffi_sqlite_step(stmt: bigint): number;
declare function ffi_sqlite_reset(stmt: bigint): number;
declare function ffi_sqlite_finalize(stmt: bigint): void;

declare function ffi_sqlite_column_type(stmt: bigint, col: number): number;
declare function ffi_sqlite_column_int64(stmt: bigint, col: number): bigint;
declare function ffi_sqlite_column_double(stmt: bigint, col: number): number;
declare function ffi_sqlite_column_text(stmt: bigint, col: number, cb: (text: string) => void): number;

declare function ffi_platform_is_macos(): boolean;
declare function ffi_reveal_file(path: string): boolean;

declare function ffi_fsevents_start(dirsNewline: string): boolean;
declare function ffi_fsevents_stop(): void;
declare function ffi_fsevents_consume_dirty(): boolean;

declare function ffi_build_trigger(obeliskHome: string): boolean;
declare function ffi_build_status(cb: (state: number, exitCode: number, output: string) => void): number;

declare function ffi_ui_init(title: string, width: number, height: number): boolean;
declare function ffi_ui_set_mode(mode: number): void;
declare function ffi_ui_set_search_text(text: string): void;
declare function ffi_ui_set_status(status: string, headerTitle: string, headerMeta: string): void;
declare function ffi_ui_set_filter_options(
  sourcesNewline: string,
  selectedSourceIdx: number,
  projectsNewline: string,
  selectedProjectIdx: number,
): void;
declare function ffi_ui_set_subagent_options(subagentsNewline: string, selectedIdx: number): void;

declare function ffi_ui_sidebar_begin(count: number): void;
declare function ffi_ui_sidebar_set_row(idx: number, primary: string, secondary: string): void;
declare function ffi_ui_sidebar_commit(selectedIdx: number): void;

declare function ffi_ui_timeline_begin(count: number): void;
declare function ffi_ui_timeline_set_row(
  idx: number,
  badge: string,
  meta: string,
  preview: string,
  isError: boolean,
): void;
declare function ffi_ui_timeline_commit(selectedIdx: number): void;

declare function ffi_ui_set_detail_text(text: string): void;
declare function ffi_ui_set_actions(
  canPrimary: boolean,
  primaryLabel: string,
  canSecondary: boolean,
  secondaryLabel: string,
  canJump: boolean,
): void;

declare function ffi_ui_next_event(
  waitMs: number,
  cb: (kind: number, arg: number, text: string) => void,
): number;
declare function ffi_ui_shutdown(): void;

// SQLite column type constants
export const SQLITE_INTEGER = 1;
export const SQLITE_FLOAT = 2;
export const SQLITE_TEXT = 3;
export const SQLITE_BLOB = 4;
export const SQLITE_NULL = 5;

// UI mode constants
export const OB_MODE_SESSIONS = 0;
export const OB_MODE_MEMORIES = 1;
export const OB_MODE_SETTINGS = 2;

// UI event constants
export const OB_EVT_NONE = 0;
export const OB_EVT_QUIT = 1;
export const OB_EVT_MODE_CHANGED = 2;
export const OB_EVT_SEARCH_CHANGED = 3;
export const OB_EVT_SOURCE_CHANGED = 4;
export const OB_EVT_PROJECT_CHANGED = 5;
export const OB_EVT_SIDEBAR_SELECTED = 6;
export const OB_EVT_TIMELINE_SELECTED = 7;
export const OB_EVT_SUBAGENT_SELECTED = 8;
export const OB_EVT_ACTION_PRIMARY = 9;
export const OB_EVT_ACTION_SECONDARY = 10;
export const OB_EVT_ACTION_JUMP = 11;
export const OB_EVT_TRIGGER_BUILD = 12;
export const OB_EVT_REFRESH = 13;
export const OB_EVT_FS_CHANGED = 14;
export const OB_EVT_BUILD_FINISHED = 15;

// Build state constants
export const OB_BUILD_IDLE = 0;
export const OB_BUILD_RUNNING = 1;
export const OB_BUILD_SUCCEEDED = 2;
export const OB_BUILD_FAILED = 3;

export function sqliteLastError(): string {
  let msg = '';
  ffi_sqlite_last_error((text: string) => {
    msg = text;
  });
  return msg;
}

export function sqliteOpenReadonly(dbPath: string): bigint {
  return ffi_sqlite_open_readonly(dbPath);
}

export function sqliteClose(db: bigint): void {
  if (db !== 0n) {
    ffi_sqlite_close(db);
  }
}

export function sqlitePragmaInt(db: bigint, name: string): number {
  return Number(ffi_sqlite_pragma_int64(db, name));
}

export function sqlitePrepare(db: bigint, sql: string): bigint {
  return ffi_sqlite_prepare(db, sql);
}

export function sqliteBindText(stmt: bigint, idx: number, val: string): void {
  const rc = ffi_sqlite_bind_text(stmt, idx, val);
  if (rc !== 0) {
    throw new Error(`SQLite bind_text(${idx}) failed (${rc}): ${sqliteLastError()}`);
  }
}

export function sqliteBindInt(stmt: bigint, idx: number, val: number): void {
  const rc = ffi_sqlite_bind_int64(stmt, idx, BigInt(Math.trunc(val)));
  if (rc !== 0) {
    throw new Error(`SQLite bind_int64(${idx}) failed (${rc}): ${sqliteLastError()}`);
  }
}

export function sqliteBindNull(stmt: bigint, idx: number): void {
  const rc = ffi_sqlite_bind_null(stmt, idx);
  if (rc !== 0) {
    throw new Error(`SQLite bind_null(${idx}) failed (${rc}): ${sqliteLastError()}`);
  }
}

export function sqliteStep(stmt: bigint): number {
  return ffi_sqlite_step(stmt);
}

export function sqliteReset(stmt: bigint): number {
  return ffi_sqlite_reset(stmt);
}

export function sqliteFinalize(stmt: bigint): void {
  if (stmt !== 0n) {
    ffi_sqlite_finalize(stmt);
  }
}

export function sqliteColumnType(stmt: bigint, col: number): number {
  return ffi_sqlite_column_type(stmt, col);
}

export function sqliteColumnInt(stmt: bigint, col: number): number {
  if (ffi_sqlite_column_type(stmt, col) === SQLITE_NULL) {
    return 0;
  }
  return Number(ffi_sqlite_column_int64(stmt, col));
}

export function sqliteColumnNullableInt(stmt: bigint, col: number): number | null {
  if (ffi_sqlite_column_type(stmt, col) === SQLITE_NULL) {
    return null;
  }
  return Number(ffi_sqlite_column_int64(stmt, col));
}

export function sqliteColumnDouble(stmt: bigint, col: number): number {
  if (ffi_sqlite_column_type(stmt, col) === SQLITE_NULL) {
    return 0;
  }
  return ffi_sqlite_column_double(stmt, col);
}

export function sqliteColumnNullableText(stmt: bigint, col: number): string | null {
  let out: string | null = null;
  const hasValue = ffi_sqlite_column_text(stmt, col, (text: string) => {
    out = text;
  });
  return hasValue !== 0 ? out : null;
}

export function sqliteColumnText(stmt: bigint, col: number, fallback = ''): string {
  const value = sqliteColumnNullableText(stmt, col);
  return value !== null ? value : fallback;
}

export function platformIsMacOS(): boolean {
  return ffi_platform_is_macos();
}

export function nativeRevealFile(filePath: string): boolean {
  return ffi_reveal_file(filePath);
}

export function fseventsStart(dirs: string[]): boolean {
  const joined = dirs.filter(d => d.length > 0).join('\n');
  if (joined.length === 0) return false;
  return ffi_fsevents_start(joined);
}

export function fseventsStop(): void {
  ffi_fsevents_stop();
}

export function fseventsConsumeDirty(): boolean {
  return ffi_fsevents_consume_dirty();
}

export function triggerObeliskBuild(obeliskHome: string): boolean {
  return ffi_build_trigger(obeliskHome);
}

export function getObeliskBuildStatus(): BuildStatusSnapshot {
  let state = OB_BUILD_IDLE;
  let exitCode = 0;
  let output = '';
  ffi_build_status((s: number, code: number, text: string) => {
    state = s;
    exitCode = code;
    output = text;
  });
  return { state, exitCode, output };
}

export function uiInit(title: string, width: number, height: number): boolean {
  return ffi_ui_init(title, width, height);
}

export function uiSetMode(mode: number): void {
  ffi_ui_set_mode(mode);
}

export function uiSetSearchText(text: string): void {
  ffi_ui_set_search_text(text);
}

export function uiSetStatus(status: string, headerTitle: string, headerMeta: string): void {
  ffi_ui_set_status(status, headerTitle, headerMeta);
}

export function uiSetFilterOptions(
  sources: string[],
  selectedSourceIdx: number,
  projects: string[],
  selectedProjectIdx: number,
): void {
  ffi_ui_set_filter_options(
    sources.join('\n'),
    selectedSourceIdx,
    projects.join('\n'),
    selectedProjectIdx,
  );
}

export function uiSetSubagentOptions(subagents: string[], selectedIdx: number): void {
  ffi_ui_set_subagent_options(subagents.join('\n'), selectedIdx);
}

export function uiSidebarUpdate(rows: Array<{ primary: string; secondary: string }>, selectedIdx: number): void {
  const count = rows.length;
  ffi_ui_sidebar_begin(count);
  for (let i = 0; i < count; i += 1) {
    const row = rows[i];
    ffi_ui_sidebar_set_row(i, row.primary, row.secondary);
  }
  ffi_ui_sidebar_commit(selectedIdx);
}

export function uiTimelineUpdate(
  rows: Array<{ badge: string; meta: string; preview: string; isError: boolean }>,
  selectedIdx: number,
): void {
  const count = rows.length;
  ffi_ui_timeline_begin(count);
  for (let i = 0; i < count; i += 1) {
    const row = rows[i];
    ffi_ui_timeline_set_row(i, row.badge, row.meta, row.preview, row.isError);
  }
  ffi_ui_timeline_commit(selectedIdx);
}

export function uiSetDetailText(text: string): void {
  ffi_ui_set_detail_text(text);
}

export function uiSetActions(
  canPrimary: boolean,
  primaryLabel: string,
  canSecondary: boolean,
  secondaryLabel: string,
  canJump: boolean,
): void {
  ffi_ui_set_actions(canPrimary, primaryLabel, canSecondary, secondaryLabel, canJump);
}

export function uiNextEvent(waitMs: number): UiEvent {
  let kind = OB_EVT_NONE;
  let arg = 0;
  let text = '';
  ffi_ui_next_event(waitMs, (k: number, a: number, t: string) => {
    kind = k;
    arg = a;
    text = t;
  });
  return { kind, arg, text };
}

export function uiShutdown(): void {
  ffi_ui_shutdown();
}
