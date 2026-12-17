// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { existsSync, realpathSync } from 'node:fs';
import {
  OB_BUILD_RUNNING,
  getObeliskBuildStatus,
  sqliteClose,
  triggerObeliskBuild,
} from './ffi.js';
import {
  ensureSpotlightNeverIndex,
  readSettingsSnapshot,
  resolveObeliskPaths,
} from './paths.js';
import {
  loadSessionDetailFromDb,
  loadSubagentDetailFromDb,
  openObeliskDbReadonly,
  queryMemories,
  queryProjects,
  querySessionAllowlistRoots,
  querySessionCatalogue,
  querySources,
  readDbPragmas,
  searchMessagesFts,
  tryOpenObeliskDbReadonly,
} from './db-queries.js';
import { formatSessionTimeline } from './diff-format.js';
import {
  revealTrustedPath,
  revealUntrustedReference,
} from './file-safety.js';
import type {
  BuildStatusSnapshot,
  ObeliskPaths,
  SettingsSnapshot,
} from './types.js';

const SLEEP_BUFFER = new Int32Array(new SharedArrayBuffer(4));

function sleepMs(ms: number): void {
  if (ms <= 0) return;
  Atomics.wait(SLEEP_BUFFER, 0, 0, Math.trunc(ms));
}

function argAt(args: string[], index: number): string {
  if (index >= 0 && index < args.length) {
    return args[index];
  }
  return '';
}

function writeJson(value: unknown): void {
  process.stdout.write(`${JSON.stringify(value)}\n`);
}

function parseNonNegativeInt(raw: string, flagName: string): number {
  const trimmed = raw.trim();
  if (!/^\d+$/.test(trimmed)) {
    throw new Error(`${flagName} requires a non-negative integer, got '${raw}'`);
  }
  const parsed = Number.parseInt(trimmed, 10);
  if (!Number.isSafeInteger(parsed) || parsed < 0) {
    throw new Error(`${flagName} requires a non-negative integer, got '${raw}'`);
  }
  return parsed;
}

export const HEADLESS_USAGE = [
  'Usage: obelisk-scriptc --headless <subcommand> [options]',
  '',
  'Subcommands:',
  '  paths',
  '  pragmas [--db <path>]',
  '  catalogue [--db <path>] [--source <s>] [--project <p>] [--search <q>] [--quiet | --titled] [--limit <n>] [--offset <n>]',
  '  sources [--db <path>]',
  '  projects [--db <path>] [--source <s>]',
  '  search <query> [--db <path>] [--session <id>] [--source <s>] [--project <p>] [--limit <n>]',
  '  session <sessionId> [--db <path>]',
  '  subagent <agentId> [--db <path>]',
  '  timeline <sessionId> [--db <path>]',
  '  memories [--db <path>]',
  '  settings [--db <path>] [--ensure-spotlight-guard] [--trigger-build] [--wait-build-ms <ms>]',
  '  reveal --path <candidate> [--session <sessionId>] [--cwd <cwd>] [--trusted] [--db <path>]',
].join('\n');

interface SplitFlagToken {
  flag: string;
  inlineValue: string | null;
}

function splitLongFlag(token: string): SplitFlagToken {
  const eqIdx = token.indexOf('=');
  if (token.startsWith('--') && eqIdx > 2) {
    return {
      flag: token.slice(0, eqIdx),
      inlineValue: token.slice(eqIdx + 1),
    };
  }
  return { flag: token, inlineValue: null };
}

function resolveDbPath(explicitDbPath: string | null): string {
  if (explicitDbPath !== null) {
    const trimmed = explicitDbPath.trim();
    if (trimmed.length === 0) {
      throw new Error('--db requires a non-empty database file path');
    }
    return trimmed;
  }
  return resolveObeliskPaths().dbPath;
}

function withReadonlyDb<T>(explicitDbPath: string | null, fn: (db: bigint) => T): T {
  const dbPath = resolveDbPath(explicitDbPath);
  const db = openObeliskDbReadonly(dbPath);
  try {
    return fn(db);
  } finally {
    sqliteClose(db);
  }
}

function cmdPaths(rest: string[], preDbPath: string | null): number {
  if (preDbPath !== null) {
    throw new Error("unknown option '--db' for 'paths'");
  }
  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    throw new Error(`unexpected argument '${tok}' for 'paths'`);
  }
  writeJson(resolveObeliskPaths());
  return 0;
}

function cmdPragmas(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else {
      throw new Error(`unknown argument '${tok}' for 'pragmas'`);
    }
  }
  const pragmas = withReadonlyDb(dbPath, (db) => readDbPragmas(db));
  writeJson(pragmas);
  return 0;
}

function cmdCatalogue(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  let source: string | undefined;
  let project: string | undefined;
  let search: string | undefined;
  let quietFlag = false;
  let titledFlag = false;
  let limit: number | undefined;
  let offset: number | undefined;
  let descending: boolean | undefined;

  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else if (flag === '--source') {
      if (inlineValue !== null) {
        source = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        source = argAt(rest, i);
      } else {
        throw new Error('--source requires a provider source value');
      }
    } else if (flag === '--project') {
      if (inlineValue !== null) {
        project = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        project = argAt(rest, i);
      } else {
        throw new Error('--project requires a project value');
      }
    } else if (flag === '--search') {
      if (inlineValue !== null) {
        search = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        search = argAt(rest, i);
      } else {
        throw new Error('--search requires a search query');
      }
    } else if (flag === '--quiet' && inlineValue === null) {
      quietFlag = true;
    } else if (flag === '--titled' && inlineValue === null) {
      titledFlag = true;
    } else if (flag === '--asc' && inlineValue === null) {
      descending = false;
    } else if (flag === '--desc' && inlineValue === null) {
      descending = true;
    } else if (flag === '--limit') {
      let rawVal = inlineValue;
      if (rawVal === null) {
        if (i + 1 >= rest.length) throw new Error('--limit requires a non-negative integer');
        i += 1;
        rawVal = argAt(rest, i);
      }
      limit = parseNonNegativeInt(rawVal, '--limit');
    } else if (flag === '--offset') {
      let rawVal = inlineValue;
      if (rawVal === null) {
        if (i + 1 >= rest.length) throw new Error('--offset requires a non-negative integer');
        i += 1;
        rawVal = argAt(rest, i);
      }
      offset = parseNonNegativeInt(rawVal, '--offset');
    } else {
      throw new Error(`unknown argument '${tok}' for 'catalogue'`);
    }
  }

  if (quietFlag && titledFlag) {
    throw new Error('catalogue accepts either --quiet or --titled, not both');
  }
  const quiet: boolean | undefined = quietFlag ? true : titledFlag ? false : undefined;

  const result = withReadonlyDb(dbPath, (db) =>
    querySessionCatalogue(db, {
      source,
      project,
      search,
      quiet,
      limit,
      offset,
      descending,
    }),
  );
  writeJson(result);
  return 0;
}

function cmdSources(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else {
      throw new Error(`unknown argument '${tok}' for 'sources'`);
    }
  }
  const result = withReadonlyDb(dbPath, (db) => querySources(db));
  writeJson(result);
  return 0;
}

function cmdProjects(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  let source: string | undefined;
  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else if (flag === '--source') {
      if (inlineValue !== null) {
        source = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        source = argAt(rest, i);
      } else {
        throw new Error('--source requires a provider source value');
      }
    } else {
      throw new Error(`unknown argument '${tok}' for 'projects'`);
    }
  }
  const result = withReadonlyDb(dbPath, (db) => queryProjects(db, source));
  writeJson(result);
  return 0;
}

function cmdSearch(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  let query: string | null = null;
  let sessionId: string | undefined;
  let source: string | undefined;
  let project: string | undefined;
  let limit: number | undefined;
  let fallback: 'and' | 'or' | undefined;
  let positionalOnly = false;

  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (!positionalOnly && (tok === '--help' || tok === '-h')) {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    if (!positionalOnly && tok === '--') {
      positionalOnly = true;
      continue;
    }
    if (!positionalOnly && tok.startsWith('-')) {
      const { flag, inlineValue } = splitLongFlag(tok);
      if (flag === '--db') {
        if (inlineValue !== null) {
          dbPath = inlineValue;
        } else if (i + 1 < rest.length) {
          i += 1;
          dbPath = argAt(rest, i);
        } else {
          throw new Error('--db requires a database path');
        }
      } else if (flag === '--session') {
        if (inlineValue !== null) {
          sessionId = inlineValue;
        } else if (i + 1 < rest.length) {
          i += 1;
          sessionId = argAt(rest, i);
        } else {
          throw new Error('--session requires a session ID');
        }
      } else if (flag === '--source') {
        if (inlineValue !== null) {
          source = inlineValue;
        } else if (i + 1 < rest.length) {
          i += 1;
          source = argAt(rest, i);
        } else {
          throw new Error('--source requires a provider source value');
        }
      } else if (flag === '--project') {
        if (inlineValue !== null) {
          project = inlineValue;
        } else if (i + 1 < rest.length) {
          i += 1;
          project = argAt(rest, i);
        } else {
          throw new Error('--project requires a project value');
        }
      } else if (flag === '--limit') {
        let rawVal = inlineValue;
        if (rawVal === null) {
          if (i + 1 >= rest.length) throw new Error('--limit requires a non-negative integer');
          i += 1;
          rawVal = argAt(rest, i);
        }
        limit = parseNonNegativeInt(rawVal, '--limit');
      } else if (flag === '--fallback') {
        let rawVal = inlineValue;
        if (rawVal === null) {
          if (i + 1 >= rest.length) throw new Error("--fallback requires 'and' or 'or'");
          i += 1;
          rawVal = argAt(rest, i);
        }
        if (rawVal !== 'and' && rawVal !== 'or') {
          throw new Error(`--fallback accepts 'and' or 'or', got '${rawVal}'`);
        }
        fallback = rawVal;
      } else {
        throw new Error(`unknown option '${tok}' for 'search'`);
      }
      continue;
    }

    if (query === null) {
      query = tok;
    } else {
      throw new Error(`unexpected extra positional argument '${tok}' for 'search'`);
    }
  }

  if (query === null || query.trim().length === 0) {
    throw new Error('search requires a non-empty <query> argument');
  }
  const searchQuery = query;
  const hits = withReadonlyDb(dbPath, (db) =>
    searchMessagesFts(db, searchQuery, {
      sessionId,
      source,
      project,
      limit,
      fallback,
    }),
  );
  writeJson(hits);
  return 0;
}

function parseSingleIdSubcommand(
  subcommand: string,
  idLabel: string,
  rest: string[],
  preDbPath: string | null,
): { helpShown: boolean; dbPath: string | null; targetId: string } {
  let dbPath = preDbPath;
  let targetId: string | null = null;
  let positionalOnly = false;

  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (!positionalOnly && (tok === '--help' || tok === '-h')) {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return { helpShown: true, dbPath, targetId: '' };
    }
    if (!positionalOnly && tok === '--') {
      positionalOnly = true;
      continue;
    }
    if (!positionalOnly && tok.startsWith('-')) {
      const { flag, inlineValue } = splitLongFlag(tok);
      if (flag === '--db') {
        if (inlineValue !== null) {
          dbPath = inlineValue;
        } else if (i + 1 < rest.length) {
          i += 1;
          dbPath = argAt(rest, i);
        } else {
          throw new Error('--db requires a database path');
        }
      } else {
        throw new Error(`unknown option '${tok}' for '${subcommand}'`);
      }
      continue;
    }

    if (targetId === null) {
      targetId = tok;
    } else {
      throw new Error(`unexpected extra positional argument '${tok}' for '${subcommand}'`);
    }
  }

  if (targetId === null || targetId.trim().length === 0) {
    throw new Error(`${subcommand} requires a ${idLabel} argument`);
  }
  return { helpShown: false, dbPath, targetId };
}

function cmdSession(rest: string[], preDbPath: string | null): number {
  const parsed = parseSingleIdSubcommand('session', '<sessionId>', rest, preDbPath);
  if (parsed.helpShown) return 0;

  const detail = withReadonlyDb(parsed.dbPath, (db) =>
    loadSessionDetailFromDb(db, parsed.targetId),
  );
  if (detail === null || detail.session === null) {
    throw new Error(`session '${parsed.targetId}' not found`);
  }
  writeJson(detail);
  return 0;
}

function cmdSubagent(rest: string[], preDbPath: string | null): number {
  const parsed = parseSingleIdSubcommand('subagent', '<agentId>', rest, preDbPath);
  if (parsed.helpShown) return 0;

  const detail = withReadonlyDb(parsed.dbPath, (db) =>
    loadSubagentDetailFromDb(db, parsed.targetId),
  );
  writeJson(detail);
  return 0;
}

function cmdTimeline(rest: string[], preDbPath: string | null): number {
  const parsed = parseSingleIdSubcommand('timeline', '<sessionId>', rest, preDbPath);
  if (parsed.helpShown) return 0;

  const payload = withReadonlyDb(parsed.dbPath, (db) => {
    const detail = loadSessionDetailFromDb(db, parsed.targetId);
    if (detail === null) {
      throw new Error(`session '${parsed.targetId}' not found`);
    }
    return {
      session: detail.session,
      rows: formatSessionTimeline(detail),
    };
  });
  writeJson(payload);
  return 0;
}

function cmdMemories(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else {
      throw new Error(`unknown argument '${tok}' for 'memories'`);
    }
  }
  const memories = withReadonlyDb(dbPath, (db) => queryMemories(db));
  writeJson(memories);
  return 0;
}

interface SettingsCommandOutput {
  settings: SettingsSnapshot;
  spotlightEnsured?: boolean;
  buildTriggered?: boolean;
  buildStatus?: BuildStatusSnapshot;
}

function cmdSettings(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  let ensureGuard = false;
  let triggerBuild = false;
  let waitBuildMs: number | null = null;

  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else if (flag === '--ensure-spotlight-guard' && inlineValue === null) {
      ensureGuard = true;
    } else if (flag === '--trigger-build' && inlineValue === null) {
      triggerBuild = true;
    } else if (flag === '--wait-build-ms') {
      let rawVal = inlineValue;
      if (rawVal === null) {
        if (i + 1 >= rest.length) throw new Error('--wait-build-ms requires a non-negative integer');
        i += 1;
        rawVal = argAt(rest, i);
      }
      waitBuildMs = parseNonNegativeInt(rawVal, '--wait-build-ms');
    } else {
      throw new Error(`unknown argument '${tok}' for 'settings'`);
    }
  }

  const basePaths = resolveObeliskPaths();
  const effectivePaths: ObeliskPaths =
    dbPath !== null && dbPath.trim().length > 0
      ? {
          layout: basePaths.layout,
          homeDir: basePaths.homeDir,
          configDir: basePaths.configDir,
          dataDir: basePaths.dataDir,
          dbPath: dbPath.trim(),
          settingsPath: basePaths.settingsPath,
          writerLockPath: basePaths.writerLockPath,
          recapDir: basePaths.recapDir,
          spotlightMarkerPath: basePaths.spotlightMarkerPath,
        }
      : basePaths;

  let spotlightEnsured: boolean | undefined;
  if (ensureGuard) {
    spotlightEnsured = ensureSpotlightNeverIndex(effectivePaths.dataDir);
  }

  let buildTriggered: boolean | undefined;
  let buildStatus: BuildStatusSnapshot | undefined;
  if (triggerBuild) {
    const obeliskHomeArg = effectivePaths.layout === 'custom' ? effectivePaths.dataDir : '';
    buildTriggered = triggerObeliskBuild(obeliskHomeArg);
    buildStatus = getObeliskBuildStatus();
  }

  if (waitBuildMs !== null) {
    const deadline = Date.now() + waitBuildMs;
    let current = getObeliskBuildStatus();
    while (current.state === OB_BUILD_RUNNING) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) break;
      sleepMs(remaining < 25 ? remaining : 25);
      current = getObeliskBuildStatus();
    }
    buildStatus = current;
    if (ensureGuard && !spotlightEnsured) {
      spotlightEnsured = ensureSpotlightNeverIndex(effectivePaths.dataDir);
    }
  }

  const opened = tryOpenObeliskDbReadonly(effectivePaths.dbPath);
  try {
    const settings = readSettingsSnapshot(effectivePaths, opened.db);
    const output: SettingsCommandOutput = { settings };
    if (spotlightEnsured !== undefined) {
      output.spotlightEnsured = spotlightEnsured;
    }
    if (buildTriggered !== undefined) {
      output.buildTriggered = buildTriggered;
    }
    if (buildStatus !== undefined) {
      output.buildStatus = buildStatus;
    }
    writeJson(output);
    return 0;
  } finally {
    sqliteClose(opened.db);
  }
}

function cmdReveal(rest: string[], preDbPath: string | null): number {
  let dbPath = preDbPath;
  let candidatePath: string | null = null;
  let sessionId: string | null = null;
  let cwd: string | null = null;
  let trusted = false;

  for (let i = 0; i < rest.length; i += 1) {
    const tok = argAt(rest, i);
    if (tok === '--help' || tok === '-h') {
      process.stdout.write(`${HEADLESS_USAGE}\n`);
      return 0;
    }
    const { flag, inlineValue } = splitLongFlag(tok);
    if (flag === '--db') {
      if (inlineValue !== null) {
        dbPath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        dbPath = argAt(rest, i);
      } else {
        throw new Error('--db requires a database path');
      }
    } else if (flag === '--path') {
      if (inlineValue !== null) {
        candidatePath = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        candidatePath = argAt(rest, i);
      } else {
        throw new Error('--path requires a target file path');
      }
    } else if (flag === '--session') {
      if (inlineValue !== null) {
        sessionId = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        sessionId = argAt(rest, i);
      } else {
        throw new Error('--session requires a session ID');
      }
    } else if (flag === '--cwd') {
      if (inlineValue !== null) {
        cwd = inlineValue;
      } else if (i + 1 < rest.length) {
        i += 1;
        cwd = argAt(rest, i);
      } else {
        throw new Error('--cwd requires a directory path');
      }
    } else if (flag === '--trusted' && inlineValue === null) {
      trusted = true;
    } else {
      throw new Error(`unknown argument '${tok}' for 'reveal'`);
    }
  }

  if (candidatePath === null || candidatePath.trim().length === 0) {
    throw new Error('reveal requires --path <candidate>');
  }

  const targetCandidate = candidatePath;

  if (trusted) {
    if (!existsSync(targetCandidate)) {
      writeJson({ allowed: false, resolvedPath: null, revealed: false });
      return 0;
    }
    let resolvedPath: string = targetCandidate;
    try {
      resolvedPath = realpathSync(targetCandidate);
    } catch {
      // Fall back to the provided path if realpath resolution fails after existsSync.
    }
    const revealed = revealTrustedPath(resolvedPath);
    writeJson({
      allowed: true,
      resolvedPath,
      revealed,
    });
    return 0;
  }

  if (sessionId !== null && sessionId.trim().length > 0) {
    const sid = sessionId.trim();
    const outcome = withReadonlyDb(dbPath, (db) => {
      const allowlistRoots = querySessionAllowlistRoots(db, sid);
      return revealUntrustedReference({
        candidatePath: targetCandidate,
        cwd,
        allowlistRoots,
      });
    });
    writeJson(outcome);
    return 0;
  }

  const allowlistRoots: string[] = cwd !== null && cwd.trim().length > 0 ? [cwd.trim()] : [];
  const outcome = revealUntrustedReference({
    candidatePath: targetCandidate,
    cwd,
    allowlistRoots,
  });
  writeJson(outcome);
  return 0;
}

export function runHeadlessCli(args: string[]): number {
  try {
    let idx = 0;
    let preDbPath: string | null = null;

    while (idx < args.length) {
      const tok = argAt(args, idx);
      if (tok === '--help' || tok === '-h') {
        process.stdout.write(`${HEADLESS_USAGE}\n`);
        return 0;
      }
      const { flag, inlineValue } = splitLongFlag(tok);
      if (flag === '--db') {
        if (inlineValue !== null) {
          preDbPath = inlineValue;
          idx += 1;
        } else if (idx + 1 < args.length) {
          preDbPath = argAt(args, idx + 1);
          idx += 2;
        } else {
          throw new Error('--db requires a database path');
        }
      } else {
        break;
      }
    }

    if (idx >= args.length) {
      throw new Error(
        'missing --headless subcommand; expected one of: paths, pragmas, catalogue, sources, projects, search, session, subagent, timeline, memories, settings, reveal',
      );
    }

    const subcommand = argAt(args, idx);
    const rest = args.slice(idx + 1);

    switch (subcommand) {
      case 'paths':
        return cmdPaths(rest, preDbPath);
      case 'pragmas':
        return cmdPragmas(rest, preDbPath);
      case 'catalogue':
        return cmdCatalogue(rest, preDbPath);
      case 'sources':
        return cmdSources(rest, preDbPath);
      case 'projects':
        return cmdProjects(rest, preDbPath);
      case 'search':
        return cmdSearch(rest, preDbPath);
      case 'session':
        return cmdSession(rest, preDbPath);
      case 'subagent':
        return cmdSubagent(rest, preDbPath);
      case 'timeline':
        return cmdTimeline(rest, preDbPath);
      case 'memories':
        return cmdMemories(rest, preDbPath);
      case 'settings':
        return cmdSettings(rest, preDbPath);
      case 'reveal':
        return cmdReveal(rest, preDbPath);
      default:
        throw new Error(
          `unknown --headless subcommand '${subcommand}'; run 'obelisk-scriptc --headless --help' for usage`,
        );
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    process.stderr.write(`obelisk-scriptc: ${message}\n`);
    return 1;
  }
}
