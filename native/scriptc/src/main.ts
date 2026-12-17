// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { runNativeViewer } from './app-controller.js';
import { HEADLESS_USAGE, runHeadlessCli } from './headless-cli.js';

const VERSION_LINE = 'obelisk-scriptc 0.1.0 (scriptc 0.6.0)';

const MAIN_USAGE = [
  VERSION_LINE,
  '',
  'Usage:',
  '  obelisk-scriptc                       Launch native macOS AppKit viewer',
  '  obelisk-scriptc --headless <cmd> ...  Run headless verification/query CLI',
  '  obelisk-scriptc --version, -v         Print version and exit',
  '  obelisk-scriptc --help, -h            Print usage and exit',
  '',
  HEADLESS_USAGE,
].join('\n');

function collectCliArgs(argv: string[]): string[] {
  const filtered: string[] = [];
  for (let i = 2; i < argv.length; i += 1) {
    if (i >= 0 && i < argv.length) {
      const arg = argv[i];
      // macOS Finder / LaunchServices may pass -psn_0_... when launching .app bundles.
      if (!arg.startsWith('-psn_')) {
        filtered.push(arg);
      }
    }
  }
  return filtered;
}

function main(): number {
  const args = collectCliArgs(process.argv);
  if (args.length === 0) {
    return runNativeViewer();
  }

  const first = args[0];
  if (first === '--version' || first === '-v') {
    process.stdout.write(`${VERSION_LINE}\n`);
    return 0;
  }

  if (first === '--help' || first === '-h') {
    process.stdout.write(`${MAIN_USAGE}\n`);
    return 0;
  }

  if (first === '--headless') {
    return runHeadlessCli(args.slice(1));
  }

  process.stderr.write(
    `obelisk-scriptc: unknown argument '${first}'. Run 'obelisk-scriptc --help' for usage or 'obelisk-scriptc --headless <subcommand>' for CLI queries.\n`,
  );
  return 1;
}

process.exitCode = main();
