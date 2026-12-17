// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { existsSync, realpathSync, statSync } from 'node:fs';
import { isAbsolute, resolve, sep } from 'node:path';
import { nativeRevealFile } from './ffi.js';

function isAppBundlePath(candidate: string): boolean {
  return /\.app(?:[/\\]|$)/i.test(candidate);
}

function isWithinRoot(target: string, root: string): boolean {
  if (target === root) {
    return true;
  }
  const prefix = root.endsWith(sep) ? root : `${root}${sep}`;
  return target.startsWith(prefix);
}

function isWithinAnyRoot(target: string, roots: string[]): boolean {
  for (let i = 0; i < roots.length; i += 1) {
    if (isWithinRoot(target, roots[i])) {
      return true;
    }
  }
  return false;
}

export function resolveSafeFileReference(opts: {
  candidatePath: string;
  cwd?: string | null;
  allowlistRoots: string[];
}): string | null {
  if (typeof opts.candidatePath !== 'string') {
    return null;
  }
  const cleaned = opts.candidatePath.trim();
  if (cleaned.length === 0 || cleaned.includes('\0') || isAppBundlePath(cleaned)) {
    return null;
  }

  const lexicalRoots: string[] = [];
  const realRoots: string[] = [];
  const seenLexical = new Set<string>();
  const seenReal = new Set<string>();

  for (let i = 0; i < opts.allowlistRoots.length; i += 1) {
    const rawRoot = opts.allowlistRoots[i];
    if (typeof rawRoot !== 'string' || rawRoot.trim().length === 0 || !isAbsolute(rawRoot)) {
      continue;
    }
    const resolvedRoot = resolve(rawRoot);
    if (!seenLexical.has(resolvedRoot)) {
      seenLexical.add(resolvedRoot);
      lexicalRoots.push(resolvedRoot);
    }
    try {
      const realRoot = realpathSync(resolvedRoot);
      if (!seenReal.has(realRoot)) {
        seenReal.add(realRoot);
        realRoots.push(realRoot);
      }
      if (!seenLexical.has(realRoot)) {
        seenLexical.add(realRoot);
        lexicalRoots.push(realRoot);
      }
    } catch {
      // Non-existent historical root directory cannot contain an existing file on disk.
    }
  }

  if (realRoots.length === 0) {
    return null;
  }

  const candidates: string[] = [];
  const seenCandidates = new Set<string>();
  const pushCandidate = (candidate: string): void => {
    if (!seenCandidates.has(candidate)) {
      seenCandidates.add(candidate);
      candidates.push(candidate);
    }
  };

  if (isAbsolute(cleaned)) {
    pushCandidate(resolve(cleaned));
  }

  if (typeof opts.cwd === 'string' && opts.cwd.trim().length > 0 && isAbsolute(opts.cwd)) {
    const resolvedCwd = resolve(opts.cwd);
    pushCandidate(resolve(resolvedCwd, `.${sep}${cleaned}`));
  }

  for (let i = 0; i < lexicalRoots.length; i += 1) {
    pushCandidate(resolve(lexicalRoots[i], `.${sep}${cleaned}`));
  }

  for (let i = 0; i < candidates.length; i += 1) {
    const candidate = candidates[i];
    if (isAppBundlePath(candidate)) {
      continue;
    }
    if (!isWithinAnyRoot(candidate, lexicalRoots)) {
      continue;
    }
    try {
      const real = realpathSync(candidate);
      if (isAppBundlePath(real)) {
        continue;
      }
      if (!isWithinAnyRoot(real, realRoots)) {
        continue;
      }
      if (statSync(real).isFile()) {
        return real;
      }
    } catch {
      // Missing or unreadable candidate path: try the next candidate base.
    }
  }

  return null;
}

export function revealTrustedPath(targetPath: string): boolean {
  if (typeof targetPath !== 'string' || targetPath.trim().length === 0 || targetPath.includes('\0')) {
    return false;
  }
  try {
    if (!existsSync(targetPath)) {
      return false;
    }
  } catch {
    // Unreachable filesystem target cannot be revealed.
    return false;
  }
  return nativeRevealFile(targetPath);
}

export function revealUntrustedReference(opts: {
  candidatePath: string;
  cwd?: string | null;
  allowlistRoots: string[];
}): { allowed: boolean; resolvedPath: string | null; revealed: boolean } {
  const resolvedPath = resolveSafeFileReference(opts);
  if (resolvedPath === null) {
    return {
      allowed: false,
      resolvedPath: null,
      revealed: false,
    };
  }
  const revealed = nativeRevealFile(resolvedPath);
  return {
    allowed: true,
    resolvedPath,
    revealed,
  };
}
