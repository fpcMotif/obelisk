// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { join } from 'node:path';

import { createAntigravityCliProvider, createAntigravityProvider, type AntigravityDatabaseOpener } from './antigravity.ts';
import { createClaudeProvider } from './claude.ts';
import { createCodexProvider } from './codex.ts';
import { createCodexHostAntigravityProvider } from './codexhost-antigravity.ts';
import { createCopilotProvider, type CopilotChronicleOpener } from './copilot.ts';
import { createDevinProvider, type DevinDatabaseOpener } from './devin.ts';
import { createHermesProvider, type HermesStoreOpener } from './hermes.ts';
import { createOmpProvider } from './omp.ts';
import { createOpencodeProvider, type OpencodeDatabaseOpener } from './opencode.ts';
import { createPiProvider } from './pi.ts';
import { createProviderRegistry, type ProviderRegistry } from './registry.ts';

export type BuiltinProviderRoots = Readonly<Record<string, string | undefined>>;

export function createBuiltinProviderRegistry(
  roots: BuiltinProviderRoots = {},
  {
    homeDir,
    codexHomeDir = homeDir,
    cwd,
    copilotUserDataRoots,
    claudeSourceRoots,
    claudeDefaultRoot,
    codexRoots,
    openCopilotChronicle,
    openHermesStore,
    openOpencodeDatabase,
    openDevinDatabase,
    openAntigravityDatabase,
  }: {
    homeDir?: string;
    codexHomeDir?: string;
    cwd?: string;
    copilotUserDataRoots?: readonly string[];
    claudeSourceRoots?: readonly string[];
    claudeDefaultRoot?: string;
    codexRoots?: readonly string[];
    openCopilotChronicle?: CopilotChronicleOpener;
    openHermesStore?: HermesStoreOpener;
    openOpencodeDatabase?: OpencodeDatabaseOpener;
    openDevinDatabase?: DevinDatabaseOpener;
    openAntigravityDatabase?: AntigravityDatabaseOpener;
  } = {},
): ProviderRegistry {
  const fallbackClaudeDefault = homeDir ? join(homeDir, '.claude') : undefined;
  const claudeRootDir = claudeSourceRoots !== undefined
    ? (claudeDefaultRoot ?? fallbackClaudeDefault ?? roots['claude'])
    : (roots['claude'] ?? claudeDefaultRoot ?? fallbackClaudeDefault);
  return createProviderRegistry([
    createAntigravityProvider({ rootDir: roots['antigravity'], homeDir, openDatabase: openAntigravityDatabase }),
    createAntigravityCliProvider({ rootDir: roots['antigravity-cli'], homeDir, openDatabase: openAntigravityDatabase }),
    createClaudeProvider({
      rootDir: claudeRootDir,
      sourceRoots: claudeSourceRoots,
    }),
    createCodexProvider({ rootDir: roots['codex'], roots: codexRoots, homeDir: codexHomeDir, cwd }),
    createCodexHostAntigravityProvider({ rootDir: roots['codexhost-antigravity'] }),
    createCopilotProvider({ rootDir: roots['copilot'], userDataRoots: copilotUserDataRoots, openChronicle: openCopilotChronicle }),
    createDevinProvider({ rootDir: roots['devin'], homeDir, openDatabase: openDevinDatabase }),
    createHermesProvider({ rootDir: roots['hermes'], openStore: openHermesStore }),
    createOmpProvider({ rootDir: roots['omp'] }),
    createOpencodeProvider({ rootDir: roots['opencode'], homeDir, openDatabase: openOpencodeDatabase }),
    createPiProvider({ rootDir: roots['pi'], cwd }),
  ]);
}
