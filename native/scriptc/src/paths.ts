// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { existsSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { readDbPragmas } from './db-queries.js';
import {
  asJsonObject,
  getJsonBoolean,
  getJsonString,
  parseJsonSafe,
} from './json-safe.js';
import type { ObeliskLayout, ObeliskPaths, SettingsSnapshot } from './types.js';

function expandTilde(value: string, homeDir: string): string {
  if (value === '~') {
    return homeDir;
  }
  if (value.startsWith('~/') || value.startsWith('~\\')) {
    return join(homeDir, value.slice(2));
  }
  return value;
}

function absoluteEnvPath(
  value: string | undefined,
  homeDir: string,
  name: string,
  expandHome: boolean,
): string | null {
  if (typeof value !== 'string' || value.trim().length === 0) {
    return null;
  }
  const expanded = expandHome ? expandTilde(value, homeDir) : value;
  if (!isAbsolute(expanded)) {
    if (name === 'OBELISK_HOME') {
      throw new Error('OBELISK_HOME must be an absolute path or begin with ~');
    }
    return null;
  }
  return resolve(expanded);
}

export function resolveObeliskPaths(
  env?: Record<string, string | undefined>,
  homeOverride?: string,
): ObeliskPaths {
  const effectiveEnv: Record<string, string | undefined> =
    env !== undefined ? env : process.env;
  const rawHome =
    typeof homeOverride === 'string' && homeOverride.trim().length > 0
      ? homeOverride
      : homedir();
  const home = resolve(rawHome);
  const legacyDir = join(home, '.obelisk');

  const configuredHome = absoluteEnvPath(
    effectiveEnv['OBELISK_HOME'],
    home,
    'OBELISK_HOME',
    true,
  );

  let layout: ObeliskLayout;
  let configDir: string;
  let dataDir: string;

  if (configuredHome !== null) {
    layout = 'custom';
    configDir = configuredHome;
    dataDir = configuredHome;
  } else if (existsSync(legacyDir)) {
    layout = 'legacy';
    configDir = legacyDir;
    dataDir = legacyDir;
  } else if (effectiveEnv['OBELISK_USE_XDG'] === '1') {
    layout = 'xdg';
    const xdgConfig = absoluteEnvPath(
      effectiveEnv['XDG_CONFIG_HOME'],
      home,
      'XDG_CONFIG_HOME',
      false,
    );
    const xdgData = absoluteEnvPath(
      effectiveEnv['XDG_DATA_HOME'],
      home,
      'XDG_DATA_HOME',
      false,
    );
    configDir = join(xdgConfig !== null ? xdgConfig : join(home, '.config'), 'obelisk');
    dataDir = join(xdgData !== null ? xdgData : join(home, '.local', 'share'), 'obelisk');
  } else {
    layout = 'legacy';
    configDir = legacyDir;
    dataDir = legacyDir;
  }

  return {
    layout,
    homeDir: home,
    configDir,
    dataDir,
    dbPath: join(dataDir, 'obelisk.sqlite'),
    settingsPath: join(configDir, 'settings.json'),
    writerLockPath: join(dataDir, 'writer.lock.sqlite'),
    recapDir: join(dataDir, 'recap'),
    spotlightMarkerPath: join(dataDir, '.metadata_never_index'),
  };
}

export function checkSpotlightNeverIndex(dataDir: string): boolean {
  if (typeof dataDir !== 'string' || dataDir.trim().length === 0) {
    return false;
  }
  const markerPath = join(dataDir, '.metadata_never_index');
  try {
    return existsSync(markerPath);
  } catch {
    // Unreachable or permission-denied directory reports marker absent.
    return false;
  }
}

export function ensureSpotlightNeverIndex(dataDir: string): boolean {
  if (typeof dataDir !== 'string' || dataDir.trim().length === 0) {
    return false;
  }
  try {
    const st = statSync(dataDir);
    if (!st.isDirectory()) {
      return false;
    }
  } catch {
    // Do not create missing dataDir on read-only viewer open.
    return false;
  }

  if (checkSpotlightNeverIndex(dataDir)) {
    return true;
  }

  const markerPath = join(dataDir, '.metadata_never_index');
  try {
    writeFileSync(markerPath, '');
  } catch {
    // Ignore EACCES/EROFS on read-only dataDir; return final check below.
  }
  return checkSpotlightNeverIndex(dataDir);
}

function normalizeConfiguredRootList(raw: unknown, homeDir: string): string[] {
  const normalizeOne = (item: unknown): string | null => {
    if (typeof item !== 'string' || item.trim().length === 0) {
      return null;
    }
    const trimmed = item.trim();
    const expanded = expandTilde(trimmed, homeDir);
    return isAbsolute(expanded) ? resolve(expanded) : expanded;
  };

  const out: string[] = [];
  const seen = new Set<string>();

  if (Array.isArray(raw)) {
    const items: unknown[] = raw;
    for (let i = 0; i < items.length; i += 1) {
      const normalized = normalizeOne(items[i]);
      if (normalized !== null && !seen.has(normalized)) {
        seen.add(normalized);
        out.push(normalized);
      }
    }
    return out;
  }

  const single = normalizeOne(raw);
  if (single !== null) {
    out.push(single);
  }
  return out;
}

function statRegularFile(filePath: string): { exists: boolean; sizeBytes: number } {
  try {
    const st = statSync(filePath);
    if (st.isFile()) {
      return { exists: true, sizeBytes: st.size };
    }
  } catch {
    // File does not exist or is unreadable.
  }
  return { exists: false, sizeBytes: 0 };
}

export function readSettingsSnapshot(paths: ObeliskPaths, db: bigint): SettingsSnapshot {
  let rawSettings: string | null = null;
  try {
    rawSettings = readFileSync(paths.settingsPath, 'utf8');
  } catch {
    // Missing or unreadable settings.json uses standard defaults.
  }

  const settingsObj = asJsonObject(parseJsonSafe(rawSettings));
  const autoRefreshVal = getJsonBoolean(settingsObj, 'autoRefresh');
  const autoRefresh = autoRefreshVal !== false;

  const rawScheme = getJsonString(settingsObj, 'editorScheme');
  const editorScheme =
    rawScheme === 'vscode'
    || rawScheme === 'vscode-insiders'
    || rawScheme === 'cursor'
    || rawScheme === 'windsurf'
    || rawScheme === 'zed'
      ? rawScheme
      : 'vscode';

  const providerMap = new Map<string, string[]>();
  if (settingsObj !== null) {
    const modernRootsObj = Object.prototype.hasOwnProperty.call(settingsObj, 'providerRoots')
      ? asJsonObject(settingsObj['providerRoots'])
      : null;
    if (modernRootsObj !== null) {
      const keys = Object.keys(modernRootsObj);
      for (let i = 0; i < keys.length; i += 1) {
        const provider = keys[i];
        const list = normalizeConfiguredRootList(modernRootsObj[provider], paths.homeDir);
        if (list.length > 0) {
          providerMap.set(provider, list);
        }
      }
    }

    const topKeys = Object.keys(settingsObj);
    for (let i = 0; i < topKeys.length; i += 1) {
      const key = topKeys[i];
      if (key === 'recapDir' || !key.endsWith('Dir') || key.length <= 3) {
        continue;
      }
      const provider = key.slice(0, key.length - 3);
      if (providerMap.has(provider)) {
        continue;
      }
      const list = normalizeConfiguredRootList(settingsObj[key], paths.homeDir);
      if (list.length > 0) {
        providerMap.set(provider, list);
      }
    }
  }

  const providerNames = [...providerMap.keys()];
  providerNames.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

  const providerRootsSummary: Array<{ provider: string; paths: string[] }> = [];
  let configuredRootsCount = 0;
  for (let i = 0; i < providerNames.length; i += 1) {
    const provider = providerNames[i];
    const rootPaths = providerMap.get(provider);
    if (rootPaths !== undefined && rootPaths.length > 0) {
      providerRootsSummary.push({ provider, paths: rootPaths });
      configuredRootsCount += rootPaths.length;
    }
  }

  const dbStat = statRegularFile(paths.dbPath);
  const walStat = statRegularFile(`${paths.dbPath}-wal`);
  const spotlightExcluded = checkSpotlightNeverIndex(paths.dataDir);
  const pragmas = db !== 0n ? readDbPragmas(db) : null;

  return {
    paths,
    dbExists: dbStat.exists,
    dbSizeBytes: dbStat.sizeBytes,
    walExists: walStat.exists,
    walSizeBytes: walStat.sizeBytes,
    spotlightExcluded,
    autoRefresh,
    editorScheme,
    configuredRootsCount,
    providerRootsSummary,
    pragmas,
  };
}
