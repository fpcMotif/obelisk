#!/usr/bin/env node
// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only


import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { types as utilTypes } from 'node:util';

import {
  DB_PATH,
  buildIndex,
  searchText,
  executeQuery,
  executeAttune,
} from '../../core/src/core.ts';

const CONTENT_NONCE_MIN_CHARS = 40;

function contentNonce(script: string): { value: string; strict: true }[] {
  const value = script.trim();
  return value.length >= CONTENT_NONCE_MIN_CHARS ? [{ value, strict: true }] : [];
}

async function main() {
  const args = process.argv.slice(2);
  const fail = (value: unknown): void => {
    const error = value instanceof Error || (['--query', '--eval'].includes(args[0]) && utilTypes.isNativeError(value))
      ? value : new Error(String(value));
    process.stdout.write(JSON.stringify({ error: error.message, stack: error.stack }) + '\n');
    process.exitCode = 1;
  };
  const emit = (value: unknown): void => {
    process.stdout.write(JSON.stringify(value, null, 2) + '\n');
  };

  if (args[0] === '--version' || args[0] === '-v') {
    const packageJson = JSON.parse(
      readFileSync(new URL('../../../package.json', import.meta.url), 'utf8'),
    ) as { version: string };
    process.stdout.write(`${packageJson.version}\n`);
    return;
  }
  if (args[0] === '--build') {
    try {
      const result = buildIndex({ force: true });
      if (!('complete' in result) || result.complete !== true) {
        const reason = 'reason' in result && typeof result.reason === 'string'
          ? result.reason
          : 'incomplete_snapshot';
        const issue = 'inventoryIssues' in result && Array.isArray(result.inventoryIssues)
          ? result.inventoryIssues[0] as { provider?: unknown; path?: unknown; error?: unknown } | undefined
          : undefined;
        let detail = '';
        if ('error' in result && typeof result.error === 'string') {
          detail = ` (${result.error})`;
        } else if (
          issue
          && typeof issue.provider === 'string'
          && typeof issue.path === 'string'
          && typeof issue.error === 'string'
        ) {
          detail = ` (${issue.provider} at ${issue.path}: ${issue.error})`;
        }
        throw new Error(`Index rebuild was not published: ${reason}${detail}`);
      }
      if ('skippedFiles' in result) {
        for (const issue of result.skippedFiles) {
          process.stderr.write(`Warning: skipped ${issue.provider} artifact ${issue.path}: ${issue.error}\n`);
        }
      }
      process.stdout.write(JSON.stringify({ ok: true, db: DB_PATH }) + '\n');
    } catch (error) { fail(error); }
    return;
  }
  if (args[0] === '--search' && args[1]) {
    try {
      // --nonce <token> marks this invocation in the transcript so the query
      // layer can identify the invoking session; it is not part of the FTS text.
      let nonce: string | undefined;
      const textParts: string[] = [];
      const searchOpts: Record<string, unknown> = {};
      const valueFlags: Record<string, string> = {
        '--limit': 'limit', '--context-limit': 'contextLimit', '--snippet-tokens': 'snippetTokens',
        '--project-path': 'projectPath', '--session-id': 'sessionId',
        '--after': 'after', '--before': 'before', '--source': 'source',
      };
      const rest = args.slice(1);
      for (let i = 0; i < rest.length; i++) {
        const arg = rest[i];
        if (arg === '--') {
          textParts.push(...rest.slice(i + 1));
          break;
        }
        // Preserve the positional text argument, even when it names a flag.
        if (i === 0) { textParts.push(arg); continue; }
        if (arg === '--nonce' || Object.hasOwn(valueFlags, arg)) {
          const value = rest[++i];
          if (!value) throw new Error(`${arg} requires a value`);
          if (arg === '--nonce') nonce = value;
          else if (['--limit', '--context-limit', '--snippet-tokens'].includes(arg)) {
            const parsed = Number(value);
            if (!Number.isInteger(parsed) || parsed < 0) throw new Error(`${arg} requires a non-negative integer`);
            searchOpts[valueFlags[arg]] = parsed;
          } else searchOpts[valueFlags[arg]] = value;
        } else if (arg.startsWith('--')) throw new Error(`Unknown --search option: ${arg}`);
        else textParts.push(arg);
      }
      if (!textParts.length) throw new Error('--search requires text');
      emit(searchText(textParts.join(' '), searchOpts, { invocationNonce: nonce }));
    } catch (error) { fail(error); }
    return;
  }
  if (args[0] === '--query' && args[1]) {
    try {
      const script = readFileSync(resolve(args[1]), 'utf8');
      // Nonce candidates, tried in order: the file path as typed (not
      // resolved), then the script content itself. The transcript records the
      // content verbatim (Write input, heredoc command text) even when the
      // path sits behind a shell variable — the documented mktemp flow — and
      // never reaches the transcript. Short scripts are not distinctive enough
      // to safely identify a session, so the path stands alone there. Content
      // is not unique by construction, so it resolves in strict mode: exactly
      // one recent matching session that itself invoked the CLI, else null.
      emit(await executeQuery(script, { invocationNonce: [args[1], ...contentNonce(script)] }));
    } catch (error) { fail(error); }
    return;
  }
  if (args[0] === '--eval') {
    try {
      let source: string | undefined;
      let nonce: string | undefined;
      let refresh = true;
      for (let i = 1; i < args.length; i++) {
        const arg = args[i];
        if (arg === '--no-refresh') refresh = false;
        else if (arg === '--nonce') {
          nonce = args[++i];
          if (!nonce) throw new Error('--nonce requires a value');
        } else if (arg.startsWith('--')) throw new Error(`Unknown --eval option: ${arg}`);
        else if (source === undefined) source = arg;
        else throw new Error('--eval takes one script; quote the whole script as a single argument');
      }
      const script = source === '-' ? readFileSync(0, 'utf8') : source;
      if (!script?.trim()) throw new Error('--eval requires a script');
      const invocationNonce = [...(nonce ? [nonce] : []), ...contentNonce(script)];
      emit(await executeQuery(script, { invocationNonce, refresh }));
    } catch (error) { fail(error); }
    return;
  }
  if (args[0] === '--attune' && args[1]) {
    try { emit(await executeAttune(readFileSync(resolve(args[1]), 'utf8'))); } catch (error) { fail(error); }
    return;
  }
  if (args[0] === 'install') {
    const npx = process.platform === 'win32' ? 'npx.cmd' : 'npx';
    const child = spawnSync(
      npx,
      ['--yes', 'skills', 'add', 'tommy0103/obelisk-skill', ...args.slice(1)],
      { stdio: 'inherit', shell: process.platform === 'win32' },
    );
    if (child.error) {
      process.stderr.write(`Unable to run the skills installer: ${child.error.message}\n`);
      process.exitCode = 1;
    } else {
      process.exitCode = child.status ?? 1;
    }
    return;
  }
  process.stderr.write('Usage:\n  obelisk install [skills options]\n  obelisk --build\n  obelisk --search "text" [--limit N] [--project-path PATH] [--session-id ID] [--snippet-tokens N] [--context-limit 0..6] [--after ISO] [--before ISO] [--source ID] [--nonce TOKEN] [-- literal text...]\n  obelisk --query <file.js>\n  obelisk --eval "code" | - [--nonce TOKEN] [--no-refresh]\n  obelisk --attune <file.js>\n');
  process.exitCode = 1;
}

void main();
