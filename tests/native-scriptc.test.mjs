// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { before, test } from 'node:test';
import assert from 'node:assert/strict';
import { execFile, execFileSync, spawnSync } from 'node:child_process';
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

import { createClaudeProvider } from '../packages/core/src/providers/claude.ts';
import { createCodexProvider } from '../packages/core/src/providers/codex.ts';
import { createKimiProvider } from '../packages/core/src/providers/kimi.ts';
import { createPiProvider } from '../packages/core/src/providers/pi.ts';
import { refreshSessionProjectPaths } from '../packages/core/src/index-finalize.ts';
import { persist } from '../packages/core/src/persist.ts';
import { assembleSessionDetail } from '../packages/core/src/session-detail.ts';
import { makeTempDir } from './temp-dirs.mjs';

const execFileAsync = promisify(execFile);

const REPO_ROOT = fileURLToPath(new URL('..', import.meta.url));
const SCRIPTC_DIR = join(REPO_ROOT, 'native', 'scriptc');
const BIN_PATH = join(SCRIPTC_DIR, 'dist', 'obelisk-scriptc');
const BUILD_SCRIPT = join(SCRIPTC_DIR, 'scripts', 'build.sh');
const SCHEMA_SQL = readFileSync(
  new URL('../packages/core/src/schema.sql', import.meta.url),
  'utf8',
);

const EDGE_SESSION_ID = 'edge-adr0007-session';
const EDGE_SUBAGENT_ID = 'edge-agent-explorer';
const CODEX_APPLY_PATCH_SESSION_ID = 'codex:00000000-0000-4000-8000-000000000011';

function fixturePath(relPath) {
  return fileURLToPath(new URL(`./fixtures/${relPath}`, import.meta.url));
}

function runBin(args, { env } = {}) {
  const mergedEnv = env ? { ...process.env, ...env } : process.env;
  for (const [key, val] of Object.entries(mergedEnv)) {
    if (val === undefined) {
      delete mergedEnv[key];
    }
  }
  const result = spawnSync(BIN_PATH, args, {
    cwd: REPO_ROOT,
    encoding: 'utf8',
    env: mergedEnv,
    timeout: 20_000,
  });
  if (result.error) {
    throw result.error;
  }
  return {
    status: result.status,
    stdout: result.stdout ?? '',
    stderr: result.stderr ?? '',
  };
}

function runHeadlessJson(args, opts) {
  const res = runBin(['--headless', ...args], opts);
  assert.equal(
    res.status,
    0,
    `expected obelisk-scriptc --headless ${args.join(' ')} to exit 0, got ${res.status}\nstderr: ${res.stderr}\nstdout: ${res.stdout}`,
  );
  return JSON.parse(res.stdout);
}

function createWalDb(dbPath) {
  mkdirSync(dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  db.exec('PRAGMA journal_mode = WAL;');
  db.exec(SCHEMA_SQL);
  return db;
}

function* buildEdgeCaseRecords(workspaceDir, widgetPath) {
  yield {
    kind: 'session',
    id: EDGE_SESSION_ID,
    title: 'ADR-0007 Edge Matrix Session',
    project: 'edge-project',
    started_at: '2026-10-01T12:00:00.000Z',
    ended_at: '2026-10-01T12:04:00.000Z',
    git_branch: 'feat/scriptc-viewer',
    version: '1.0.0',
    message_count: 9,
    countMode: 'total',
    jsonl_path: join(workspaceDir, 'edge.jsonl'),
    source: 'claude',
  };

  // 1. Opening human request with searchable content including hyphenated terms.
  yield {
    kind: 'message',
    uuid: 'edge-01-user-open',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:00.000Z',
    role: 'user',
    text: 'Run adapter-review skill, apply-patch style edit on widget.ts, and verify uniqueKangarooToken.',
    content_type: 'text',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };

  // 2. Assistant message with `:think` child blocks sharing the exact same timestamp
  // (sorting after `edge-02-parent` by UUID, exercising Pass 1 `:think` parent attachment).
  yield {
    kind: 'message',
    uuid: 'edge-02-parent',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'edge-01-user-open',
    timestamp: '2026-10-01T12:00:05.000Z',
    role: 'assistant',
    text: 'Attached parent reasoning response with uniqueKangarooToken uniqueKangarooToken uniqueKangarooToken.',
    content_type: 'text',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 140,
    output_tokens: 55,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-02-parent:think:0',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'edge-02-parent',
    timestamp: '2026-10-01T12:00:05.000Z',
    role: 'assistant',
    text: 'First :think block attached directly to parent.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-02-parent:think:1',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'edge-02-parent',
    timestamp: '2026-10-01T12:00:05.000Z',
    role: 'assistant',
    text: 'Second :think block attached directly to parent.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message-turn-duration',
    uuid: 'edge-02-parent',
    turn_duration_ms: 1850,
  };

  // 3. Consecutive standalone thinking messages merging onto the next assistant Skill tool_use,
  // followed by an omitted tool_result and folded `skill_instructions` (`_skillMd`).
  yield {
    kind: 'message',
    uuid: 'edge-03-seq-think-a',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:10.000Z',
    role: 'assistant',
    text: 'Sequential thinking step alpha.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-03-seq-think-b',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:11.000Z',
    role: 'assistant',
    text: 'Sequential thinking step beta.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-04-skill-call',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:12.000Z',
    role: 'assistant',
    text: null,
    content_type: 'tool_use',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 40,
    output_tokens: 15,
    cwd: workspaceDir,
    skill: 'adapter-review',
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_call',
    id: 'tc-skill-1',
    message_uuid: 'edge-04-skill-call',
    session_id: EDGE_SESSION_ID,
    name: 'Skill',
    presentation: 'skill',
    input_json: JSON.stringify({ skill: 'adapter-review' }),
    file_path: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-04-skill-result',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: 'edge-04-skill-call',
    timestamp: '2026-10-01T12:00:13.000Z',
    role: 'user',
    text: 'Launching skill: adapter-review',
    content_type: 'tool_result',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'tc-skill-1',
    message_uuid: 'edge-04-skill-result',
    session_id: EDGE_SESSION_ID,
    content: 'Launching skill: adapter-review',
    file_path: null,
    is_error: 0,
  };
  yield {
    kind: 'message',
    uuid: 'edge-04-skill-md',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: 'edge-04-skill-result',
    timestamp: '2026-10-01T12:00:14.000Z',
    role: 'user',
    text: '# Adapter Review Skill\nVerify canonical transcript conformance before delivery.',
    content_type: 'skill_instructions',
    is_meta: 1,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: 'adapter-review',
    source: 'claude',
    harness_kind: 'instruction',
  };

  // 4. Multi-tool `tool_use` sequence intentionally ordered non-alphabetically (`Edit` before `Bash`,
  // then `Task` before `AgentScript`) so `ORDER BY tc.rowid` is verified against `(session_id, name)`.
  yield {
    kind: 'message',
    uuid: 'edge-05-tools-a',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:20.000Z',
    role: 'assistant',
    text: 'Updating widget.ts and running verification suite.',
    content_type: 'tool_use',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 95,
    output_tokens: 60,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_call',
    id: 'tc-z-edit-1',
    message_uuid: 'edge-05-tools-a',
    session_id: EDGE_SESSION_ID,
    name: 'Edit',
    presentation: 'default',
    input_json: JSON.stringify({
      file_path: widgetPath,
      old_string: 'const count = 1;\nexport default count;',
      new_string: 'const count = 2;\nexport default count;',
    }),
    file_path: widgetPath,
  };
  yield {
    kind: 'tool_call',
    id: 'tc-a-bash-err-1',
    message_uuid: 'edge-05-tools-a',
    session_id: EDGE_SESSION_ID,
    name: 'Bash',
    presentation: 'default',
    input_json: JSON.stringify({
      command: 'npm run verify-widget',
      description: 'Execute widget verification',
    }),
    file_path: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-05-tools-res-a',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: 'edge-05-tools-a',
    timestamp: '2026-10-01T12:00:21.000Z',
    role: 'user',
    text: 'tool output batch 1',
    content_type: 'tool_result',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'tc-z-edit-1',
    message_uuid: 'edge-05-tools-res-a',
    session_id: EDGE_SESSION_ID,
    content: 'Updated widget.ts successfully.',
    file_path: widgetPath,
    is_error: 0,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'tc-a-bash-err-1',
    message_uuid: 'edge-05-tools-res-a',
    session_id: EDGE_SESSION_ID,
    content: 'Exit code 1\nError: widget count mismatch',
    file_path: null,
    is_error: 1,
  };

  // Consecutive `tool_use` merged into `edge-05-tools-a` with subagent + workflow attachments.
  yield {
    kind: 'message',
    uuid: 'edge-05-tools-b',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'edge-05-tools-res-a',
    timestamp: '2026-10-01T12:00:22.000Z',
    role: 'assistant',
    text: null,
    content_type: 'tool_use',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 70,
    output_tokens: 35,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_call',
    id: 'tc-subagent-1',
    message_uuid: 'edge-05-tools-b',
    session_id: EDGE_SESSION_ID,
    name: 'Task',
    presentation: 'default',
    input_json: JSON.stringify({
      description: 'Inspect widget dependencies',
      subagent_type: 'Explore',
    }),
    file_path: null,
  };
  yield {
    kind: 'tool_call',
    id: 'tc-workflow-1',
    message_uuid: 'edge-05-tools-b',
    session_id: EDGE_SESSION_ID,
    name: 'AgentScript',
    presentation: 'default',
    input_json: JSON.stringify({ workflow: 'audit-pipeline' }),
    file_path: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-05-tools-res-b',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: 'edge-05-tools-b',
    timestamp: '2026-10-01T12:00:23.000Z',
    role: 'user',
    text: 'tool output batch 2',
    content_type: 'tool_result',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'tc-subagent-1',
    message_uuid: 'edge-05-tools-res-b',
    session_id: EDGE_SESSION_ID,
    content: 'Subagent finished dependency scan.',
    file_path: null,
    is_error: 0,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'tc-workflow-1',
    message_uuid: 'edge-05-tools-res-b',
    session_id: EDGE_SESSION_ID,
    content: 'Workflow run wf-run-1 completed.',
    file_path: null,
    is_error: 0,
  };

  // 5. Subagent record + subagent transcript messages/tool calls/results (including an inactive subagent row).
  yield {
    kind: 'subagent',
    agent_id: EDGE_SUBAGENT_ID,
    session_id: EDGE_SESSION_ID,
    parent_tool_use_id: 'tc-subagent-1',
    agent_type: 'Explore',
    description: 'Inspect widget dependencies',
    duration_ms: 920,
    total_tokens: 310,
  };
  yield {
    kind: 'message',
    uuid: 'sa-edge-01-user',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: null,
    timestamp: '2026-10-01T12:00:22.100Z',
    role: 'user',
    text: 'Scan imports in src/widget.ts',
    content_type: 'text',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 1,
    agent_id: EDGE_SUBAGENT_ID,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'sa-edge-02-read',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'sa-edge-01-user',
    timestamp: '2026-10-01T12:00:22.250Z',
    role: 'assistant',
    text: 'Reading widget.ts inside subagent.',
    content_type: 'tool_use',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-haiku-4-5',
    is_sidechain: 1,
    agent_id: EDGE_SUBAGENT_ID,
    input_tokens: 180,
    output_tokens: 40,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_call',
    id: 'sa-tc-read-1',
    message_uuid: 'sa-edge-02-read',
    session_id: EDGE_SESSION_ID,
    name: 'Read',
    presentation: 'default',
    input_json: JSON.stringify({ file_path: widgetPath }),
    file_path: widgetPath,
  };
  yield {
    kind: 'message',
    uuid: 'sa-edge-03-res',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: 'sa-edge-02-read',
    timestamp: '2026-10-01T12:00:22.350Z',
    role: 'user',
    text: 'const count = 2;',
    content_type: 'tool_result',
    is_meta: 0,
    visibility: 'visible',
    model: null,
    is_sidechain: 1,
    agent_id: EDGE_SUBAGENT_ID,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'tool_result',
    tool_use_id: 'sa-tc-read-1',
    message_uuid: 'sa-edge-03-res',
    session_id: EDGE_SESSION_ID,
    content: 'const count = 2;\nexport default count;\n',
    file_path: widgetPath,
    is_error: 0,
  };
  yield {
    kind: 'message',
    uuid: 'sa-edge-04-inactive',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'sa-edge-03-res',
    timestamp: '2026-10-01T12:00:22.450Z',
    role: 'assistant',
    text: 'inactiveSubagentSentinel99',
    content_type: 'text',
    is_meta: 0,
    visibility: 'inactive',
    model: 'claude-haiku-4-5',
    is_sidechain: 1,
    agent_id: EDGE_SUBAGENT_ID,
    input_tokens: 10,
    output_tokens: 5,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'sa-edge-05-done',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: 'sa-edge-03-res',
    timestamp: '2026-10-01T12:00:22.550Z',
    role: 'assistant',
    text: 'No external dependencies found in widget.ts.',
    content_type: 'text',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-haiku-4-5',
    is_sidechain: 1,
    agent_id: EDGE_SUBAGENT_ID,
    input_tokens: 60,
    output_tokens: 15,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };

  // 6. Workflow + workflow_agents attached to `tc-workflow-1`.
  yield {
    kind: 'workflow',
    run_id: 'wf-run-1',
    session_id: EDGE_SESSION_ID,
    parent_tool_use_id: 'tc-workflow-1',
    task_id: 'task-audit',
    script: 'parallel(lint, test)',
    result_json: JSON.stringify({ passed: true }),
    timestamp: '2026-10-01T12:00:22.800Z',
    agent_count: 2,
    duration_ms: 1400,
    total_tokens: 540,
    status: 'completed',
    workflow_name: 'audit-pipeline',
  };
  yield {
    kind: 'workflow_agent',
    agent_id: 'wf-agent-1',
    run_id: 'wf-run-1',
    session_id: EDGE_SESSION_ID,
    agent_type: 'auditor',
    description: 'Lint check',
    phase: 'verify',
    label: 'lint-worker',
    model: 'claude-sonnet-4-6',
    state: 'succeeded',
    duration_ms: 600,
    tokens: 220,
    tool_calls: 3,
  };
  yield {
    kind: 'workflow_agent',
    agent_id: 'wf-agent-2',
    run_id: 'wf-run-1',
    session_id: EDGE_SESSION_ID,
    agent_type: 'tester',
    description: 'Unit check',
    phase: 'verify',
    label: 'test-worker',
    model: 'claude-sonnet-4-6',
    state: 'succeeded',
    duration_ms: 800,
    tokens: 320,
    tool_calls: 4,
  };

  // 7. Visible `is_meta: 1` harness reminder (shown in detail/timeline, excluded from FTS search).
  yield {
    kind: 'message',
    uuid: 'edge-06-meta-visible',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: null,
    timestamp: '2026-10-01T12:01:00.000Z',
    role: 'user',
    text: 'metaOnlyReminderSentinelXyz99',
    content_type: 'text',
    is_meta: 1,
    visibility: 'visible',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: 'reminder',
  };

  // 8. `inactive` and `hidden` messages (excluded from session detail, timeline, and FTS search).
  yield {
    kind: 'message',
    uuid: 'edge-07-inactive',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:01:10.000Z',
    role: 'assistant',
    text: 'inactiveBranchSentinelUnicorn99',
    content_type: 'text',
    is_meta: 0,
    visibility: 'inactive',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 25,
    output_tokens: 10,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-08-hidden',
    session_id: EDGE_SESSION_ID,
    type: 'user',
    parent_uuid: null,
    timestamp: '2026-10-01T12:01:20.000Z',
    role: 'user',
    text: 'hiddenEnvelopeSentinelDragon99',
    content_type: 'text',
    is_meta: 0,
    visibility: 'hidden',
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: 'envelope',
  };

  // 9. Visible + inactive summaries.
  yield {
    kind: 'summary',
    id: 'sum-edge-visible',
    session_id: EDGE_SESSION_ID,
    timestamp: '2026-10-01T12:02:00.000Z',
    source: 'claude',
    content: 'Compacted earlier widget setup turns.',
    visibility: 'visible',
    input_tokens: 400,
    output_tokens: 90,
  };
  yield {
    kind: 'summary',
    id: 'sum-edge-inactive',
    session_id: EDGE_SESSION_ID,
    timestamp: '2026-10-01T12:02:05.000Z',
    source: 'claude',
    content: 'Superseded branch summary.',
    visibility: 'inactive',
    input_tokens: 100,
    output_tokens: 20,
  };

  // 10. Final visible assistant summary message + trailing consecutive standalone thinking blocks.
  yield {
    kind: 'message',
    uuid: 'edge-09-final-text',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:03:00.000Z',
    role: 'assistant',
    text: 'Completed widget.ts update and verified uniqueKangarooToken.',
    content_type: 'text',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: 85,
    output_tokens: 28,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-10-tail-think-a',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:03:30.000Z',
    role: 'assistant',
    text: 'Trailing standalone thinking part one.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };
  yield {
    kind: 'message',
    uuid: 'edge-10-tail-think-b',
    session_id: EDGE_SESSION_ID,
    type: 'assistant',
    parent_uuid: null,
    timestamp: '2026-10-01T12:03:31.000Z',
    role: 'assistant',
    text: 'Trailing standalone thinking part two.',
    content_type: 'thinking',
    is_meta: 0,
    visibility: 'visible',
    model: 'claude-sonnet-4-6',
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: workspaceDir,
    skill: null,
    source: 'claude',
    harness_kind: null,
  };

  return '1759320000000:25:edge-cursor';
}

function seedMultiProviderFixtureCorpus() {
  const root = makeTempDir('scriptc-fixture-');
  const dbPath = join(root, 'obelisk.sqlite');
  const db = createWalDb(dbPath);

  // 1. Stage Claude fixtures (`custom-title-session.jsonl` & `mid-turn-interject-redacted.jsonl`).
  const claudeRoot = join(root, 'claude-root');
  const claudeTitleDir = join(claudeRoot, 'projects', '-private-tmp-obelisk-title-capture');
  const claudeInterjectDir = join(claudeRoot, 'projects', '-redacted-project');
  mkdirSync(claudeTitleDir, { recursive: true });
  mkdirSync(claudeInterjectDir, { recursive: true });
  cpSync(
    fixturePath('claude/custom-title-session.jsonl'),
    join(claudeTitleDir, 'e3d532d5-1980-4b10-92dc-34bd2af2ea8f.jsonl'),
  );
  cpSync(
    fixturePath('claude/mid-turn-interject-redacted.jsonl'),
    join(claudeInterjectDir, 'd2510000-0000-4000-8000-000000000001.jsonl'),
  );

  // 2. Stage Codex fixtures (`codex-apply-patch.jsonl` & `codex/real-rollout-structural-sanitized.jsonl`).
  const codexRoot = join(root, 'codex-root');
  const codexSessionsDir = join(codexRoot, 'sessions', '2026', '09', '06');
  mkdirSync(codexSessionsDir, { recursive: true });
  cpSync(
    fixturePath('codex-apply-patch.jsonl'),
    join(
      codexSessionsDir,
      'rollout-2026-09-06T01-01-33-00000000-0000-4000-8000-000000000011.jsonl',
    ),
  );
  cpSync(
    fixturePath('codex/real-rollout-structural-sanitized.jsonl'),
    join(codexSessionsDir, 'rollout-2026-09-06T02-00-00-p-0002.jsonl'),
  );

  // 3. Stage Kimi fixtures (`kimi/manifest-session/` + a Kimi session with a real subagent wire log).
  const kimiRoot = join(root, 'kimi-root');
  const kimiManifestTarget = join(
    kimiRoot,
    'sessions',
    'wd_fixture_manifest',
    'session_fixture_manifest',
  );
  mkdirSync(dirname(kimiManifestTarget), { recursive: true });
  cpSync(fixturePath('kimi/manifest-session'), kimiManifestTarget, { recursive: true });

  const kimiSubagentSession = join(kimiRoot, 'sessions', 'wd_subagent', 'session_kimi_sub');
  mkdirSync(join(kimiSubagentSession, 'agents', 'main'), { recursive: true });
  mkdirSync(join(kimiSubagentSession, 'agents', 'agent-7'), { recursive: true });
  writeFileSync(
    join(kimiSubagentSession, 'state.json'),
    JSON.stringify({
      title: 'Kimi Subagent Session',
      createdAt: '2026-07-20T10:00:00.000Z',
      updatedAt: '2026-07-20T10:01:00.000Z',
      workDir: '/tmp/kimi-subagent-project',
      agents: {
        main: { type: 'main' },
        'agent-7': { type: 'sub', parentAgentId: 'main', labels: { profile: 'explore' } },
      },
    }),
  );
  writeFileSync(
    join(kimiSubagentSession, 'agents', 'main', 'wire.jsonl'),
    [
      { type: 'metadata', protocol_version: '1.5', created_at: 1753005600000 },
      { type: 'config.update', time: 1753005600100, modelAlias: 'kimi-k2' },
      {
        type: 'context.append_message',
        time: 1753005601000,
        message: {
          role: 'user',
          content: [{ type: 'text', text: 'inspect kimi subagent project' }],
          toolCalls: [],
          origin: { kind: 'user' },
        },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005602000,
        event: { type: 'step.begin', uuid: 'step-1', turnId: '0' },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005602100,
        event: {
          type: 'content.part',
          uuid: 'thinking-1',
          stepUuid: 'step-1',
          part: { type: 'thinking', thinking: 'Kimi reasoning before Read' },
        },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005602200,
        event: {
          type: 'tool.call',
          uuid: 'tool-event-1',
          stepUuid: 'step-1',
          toolCallId: 'call-1',
          name: 'Read',
          args: { file_path: '/tmp/kimi-subagent-project/index.ts' },
        },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005602300,
        event: {
          type: 'tool.result',
          parentUuid: 'tool-result-1',
          toolCallId: 'call-1',
          result: { output: 'agent_id: agent-7\nkimi file body', isError: false },
        },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005602500,
        event: {
          type: 'content.part',
          uuid: 'text-1',
          stepUuid: 'step-1',
          part: { type: 'text', text: 'Kimi main response complete' },
        },
      },
      {
        type: 'context.append_loop_event',
        time: 1753005603000,
        event: {
          type: 'step.end',
          uuid: 'step-1',
          usage: { inputOther: 7, inputCacheRead: 3, inputCacheCreation: 2, output: 3 },
        },
      },
      {
        type: 'context.apply_compaction',
        time: 1753005604000,
        summary: 'Kimi compaction summary',
        compactedCount: 2,
      },
    ]
      .map((line) => JSON.stringify(line))
      .join('\n') + '\n',
  );
  writeFileSync(
    join(kimiSubagentSession, 'agents', 'agent-7', 'wire.jsonl'),
    [
      { type: 'metadata', protocol_version: '1.5', created_at: 1753005600000 },
      {
        type: 'context.append_message',
        time: 1753005602400,
        message: {
          role: 'user',
          content: [{ type: 'text', text: 'kimi child subagent prompt' }],
          toolCalls: [],
          origin: { kind: 'system_trigger', name: 'subagent' },
        },
      },
    ]
      .map((line) => JSON.stringify(line))
      .join('\n') + '\n',
  );

  // 4. Stage Pi fixtures (`pi/tool-session.jsonl`, `pi/harness-checkpoint-fork.jsonl`,
  // `pi/harness-source.jsonl`, plus a branched `harness-checkpoint-fork.jsonl` variant with an
  // inactive sibling branch rewound via Pi's `leaf` entry).
  const piRoot = join(root, 'pi-root');
  mkdirSync(join(piRoot, 'tool-proj'), { recursive: true });
  mkdirSync(join(piRoot, 'fork-proj'), { recursive: true });
  mkdirSync(join(piRoot, 'source-proj'), { recursive: true });
  mkdirSync(join(piRoot, 'fork-branch-proj'), { recursive: true });

  cpSync(fixturePath('pi/tool-session.jsonl'), join(piRoot, 'tool-proj', 'tool-session.jsonl'));
  const rawCheckpointFork = readFileSync(fixturePath('pi/harness-checkpoint-fork.jsonl'), 'utf8');
  writeFileSync(join(piRoot, 'fork-proj', 'harness-checkpoint-fork.jsonl'), rawCheckpointFork);
  cpSync(
    fixturePath('pi/harness-source.jsonl'),
    join(piRoot, 'source-proj', 'harness-source.jsonl'),
  );

  // Build a branched variant of `harness-checkpoint-fork.jsonl` in its own cwd where an abandoned
  // branch (`abandoned-fork-user`, `abandoned-fork-assistant`) is superseded by the active leaf.
  const forkLines = rawCheckpointFork
    .trim()
    .split('\n')
    .map((line) => JSON.parse(line));
  forkLines[0] = {
    ...forkLines[0],
    id: 'harness-checkpoint-fork-branched',
    cwd: '/tmp/pi-harness-branched-project',
  };
  forkLines.push(
    {
      type: 'message',
      id: 'abandoned-u1',
      parentId: '2bd121f3',
      timestamp: '2026-08-02T10:17:40.695Z',
      message: {
        role: 'user',
        content: 'piForkInactiveUserSentinel99',
        timestamp: 1785664806000,
      },
    },
    {
      type: 'message',
      id: 'abandoned-a1',
      parentId: 'abandoned-u1',
      timestamp: '2026-08-02T10:17:40.696Z',
      message: {
        role: 'assistant',
        content: [{ type: 'text', text: 'piForkInactiveAssistantSentinel99' }],
        api: 'openai-responses',
        provider: 'obelisk-probe',
        model: 'probe-model',
        stopReason: 'stop',
        timestamp: 1785664807000,
      },
    },
    {
      type: 'leaf',
      id: 'rewind-to-active-fork',
      parentId: 'abandoned-a1',
      timestamp: '2026-08-02T10:17:40.697Z',
      targetId: '4bb3c8bd',
    },
  );
  writeFileSync(
    join(piRoot, 'fork-branch-proj', 'harness-checkpoint-fork-branched.jsonl'),
    `${forkLines.map((line) => JSON.stringify(line)).join('\n')}\n`,
  );

  // Discover and persist every unit across all 4 built-in providers.
  const providers = [
    createClaudeProvider({ rootDir: claudeRoot }),
    createCodexProvider({ rootDir: codexRoot }),
    createKimiProvider({ rootDir: kimiRoot }),
    createPiProvider({ rootDir: piRoot }),
  ];

  for (const provider of providers) {
    const units = provider.discover({ lastCursor: () => null });
    assert.ok(
      units.length > 0,
      `expected provider ${provider.name} to discover staged fixtures`,
    );
    for (const unit of units) {
      persist(db, unit, provider.parse(unit, null));
    }
  }

  // 5. Persist the ADR-0007 edge-case session (with real workspace files for safe reveal verification).
  const edgeWorkspaceDir = makeTempDir('scriptc-edge-workspace-');
  mkdirSync(join(edgeWorkspaceDir, 'src'), { recursive: true });
  const widgetPath = join(edgeWorkspaceDir, 'src', 'widget.ts');
  writeFileSync(widgetPath, 'const count = 2;\nexport default count;\n');

  persist(
    db,
    { key: join(edgeWorkspaceDir, 'edge.jsonl'), sessionId: EDGE_SESSION_ID },
    buildEdgeCaseRecords(edgeWorkspaceDir, widgetPath),
  );

  // Backfill `project_path` on sessions and rebuild FTS5 external-content index.
  refreshSessionProjectPaths(db);
  db.exec("INSERT INTO messages_fts(messages_fts) VALUES('rebuild');");

  // Seed stock `memories` records (active file, archived file, and missing file).
  const memoriesDir = join(root, 'recap');
  mkdirSync(memoriesDir, { recursive: true });
  const activeMemoryPath = join(memoriesDir, 'mem-active.md');
  const activeMemoryBody = [
    '# Widget Count Architecture',
    '',
    'Verified UTF-8 content: café 🚀 日本語 — widget counter uses canonical export.',
    '',
  ].join('\n');
  writeFileSync(activeMemoryPath, activeMemoryBody, 'utf8');

  const archivedMemoryPath = join(memoriesDir, 'mem-archived.md');
  const archivedMemoryBody = '# Legacy Widget Notes\n\nSuperseded after ADR-0007 migration.\n';
  writeFileSync(archivedMemoryPath, archivedMemoryBody, 'utf8');

  const missingMemoryPath = join(memoriesDir, 'mem-deleted-from-disk.md');

  const insertMemory = db.prepare(`
    INSERT INTO memories (
      id, session_id, project, message_start, message_end,
      path, anchors, summary, created_at, deleted_at, deleted_reason
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);
  insertMemory.run(
    'mem-active-file',
    EDGE_SESSION_ID,
    'edge-project',
    'edge-01-user-open',
    'edge-09-final-text',
    activeMemoryPath,
    JSON.stringify(['src/widget.ts', 'packages/core/src/schema.sql']),
    'Widget export decision',
    '2026-10-02T10:00:00.000Z',
    null,
    null,
  );
  insertMemory.run(
    'mem-archived-file',
    EDGE_SESSION_ID,
    'edge-project',
    'edge-01-user-open',
    'edge-02-parent',
    archivedMemoryPath,
    JSON.stringify(['src/widget.ts']),
    'Archived widget draft',
    '2026-10-01T09:00:00.000Z',
    '2026-10-03T15:30:00.000Z',
    'superseded by mem-active-file',
  );
  insertMemory.run(
    'mem-missing-file',
    null,
    'orphan-project',
    null,
    null,
    missingMemoryPath,
    '[]',
    'Memory with missing local markdown file',
    '2026-09-30T08:00:00.000Z',
    null,
    null,
  );
  db.exec("INSERT INTO memories_fts(memories_fts) VALUES('rebuild');");

  db.close();
  return {
    root,
    dbPath,
    edgeWorkspaceDir,
    widgetPath,
    activeMemoryPath,
    activeMemoryBody,
    archivedMemoryPath,
    archivedMemoryBody,
    missingMemoryPath,
  };
}

function loadCoreSessionDetail(db, sessionId) {
  const session = db.prepare('SELECT * FROM sessions WHERE id = ?').get(sessionId);
  const messages = db
    .prepare(
      `
      SELECT * FROM messages
      WHERE session_id = ?
        AND (agent_id IS NULL OR agent_id = '' OR agent_id = session_id)
        AND COALESCE(visibility, 'visible') = 'visible'
      ORDER BY timestamp, uuid
      `,
    )
    .all(sessionId);
  const toolCalls = db
    .prepare(
      `
      SELECT tc.* FROM messages m
      CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
      WHERE m.session_id = ?
        AND (m.agent_id IS NULL OR m.agent_id = '' OR m.agent_id = m.session_id)
        AND COALESCE(m.visibility, 'visible') = 'visible'
        AND tc.session_id = ?
      ORDER BY tc.rowid
      `,
    )
    .all(sessionId, sessionId);
  const toolResults = db
    .prepare(
      `
      SELECT tr.* FROM messages m
      CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
      WHERE m.session_id = ?
        AND (m.agent_id IS NULL OR m.agent_id = '' OR m.agent_id = m.session_id)
        AND COALESCE(m.visibility, 'visible') = 'visible'
        AND tr.session_id = ?
      ORDER BY tr.rowid
      `,
    )
    .all(sessionId, sessionId);
  const subagents = db
    .prepare('SELECT * FROM subagents WHERE session_id = ? ORDER BY rowid')
    .all(sessionId);
  const workflows = db
    .prepare('SELECT * FROM workflows WHERE session_id = ? ORDER BY rowid')
    .all(sessionId)
    .map((wf) => ({
      ...wf,
      agents: db
        .prepare('SELECT * FROM workflow_agents WHERE run_id = ? ORDER BY rowid')
        .all(wf.run_id),
    }));
  const summaries = db
    .prepare(
      `
      SELECT * FROM summaries
      WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible'
      ORDER BY rowid
      `,
    )
    .all(sessionId);
  return assembleSessionDetail({
    session,
    messages,
    toolCalls,
    toolResults,
    subagents,
    workflows,
    summaries,
  });
}

function loadCoreSubagentDetail(db, agentId) {
  const messages = db
    .prepare(
      `
      SELECT * FROM messages
      WHERE agent_id = ? AND COALESCE(visibility, 'visible') = 'visible'
      ORDER BY timestamp, uuid
      `,
    )
    .all(agentId);
  const toolCalls = db
    .prepare(
      `
      SELECT tc.* FROM tool_calls tc
      JOIN messages m ON m.uuid = tc.message_uuid
      WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY tc.rowid
      `,
    )
    .all(agentId);
  const toolResults = db
    .prepare(
      `
      SELECT tr.* FROM tool_results tr
      JOIN messages m ON m.uuid = tr.message_uuid
      WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      ORDER BY tr.rowid
      `,
    )
    .all(agentId);
  const subagents = db
    .prepare(
      `
      SELECT * FROM subagents
      WHERE parent_tool_use_id IN (
        SELECT tc.id FROM tool_calls tc
        JOIN messages m ON m.uuid = tc.message_uuid
        WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      )
      ORDER BY rowid
      `,
    )
    .all(agentId);
  const workflows = db
    .prepare(
      `
      SELECT * FROM workflows
      WHERE parent_tool_use_id IN (
        SELECT tc.id FROM tool_calls tc
        JOIN messages m ON m.uuid = tc.message_uuid
        WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
      )
      ORDER BY rowid
      `,
    )
    .all(agentId)
    .map((wf) => ({
      ...wf,
      agents: db
        .prepare('SELECT * FROM workflow_agents WHERE run_id = ? ORDER BY rowid')
        .all(wf.run_id),
    }));
  return assembleSessionDetail({
    messages,
    toolCalls,
    toolResults,
    subagents,
    workflows,
    summaries: [],
  });
}

function projectCanonicalWorkflow(wf) {
  return {
    run_id: wf.run_id,
    parent_tool_use_id: wf.parent_tool_use_id ?? null,
    workflow_name: wf.workflow_name ?? null,
    status: wf.status ?? null,
    duration_ms: wf.duration_ms ?? null,
    total_tokens: wf.total_tokens ?? null,
    agent_count: wf.agent_count ?? 0,
    agents: (wf.agents ?? []).map((ag) => ({
      agent_id: ag.agent_id,
      phase: ag.phase ?? null,
      label: ag.label ?? null,
      state: ag.state ?? null,
      tokens: ag.tokens ?? null,
      duration_ms: ag.duration_ms ?? null,
    })),
  };
}

function projectCanonicalDetail(detail) {
  return {
    session: detail.session
      ? {
          id: detail.session.id,
          title: detail.session.title ?? null,
          project: detail.session.project ?? null,
          started_at: detail.session.started_at ?? null,
          ended_at: detail.session.ended_at ?? null,
          git_branch: detail.session.git_branch ?? null,
          version: detail.session.version ?? null,
          message_count: detail.session.message_count ?? 0,
          jsonl_path: detail.session.jsonl_path ?? '',
          source: detail.session.source ?? '',
        }
      : null,
    messages: detail.messages.map((msg) => ({
      uuid: msg.uuid,
      session_id: msg.session_id ?? null,
      type: msg.type,
      timestamp: msg.timestamp ?? null,
      text: msg.text ?? null,
      content_type: msg.content_type ?? null,
      is_meta: msg.is_meta ? 1 : 0,
      cwd: msg.cwd ?? null,
      turn_duration_ms: msg.turn_duration_ms ?? null,
      _thinking: msg._thinking ?? null,
      _skillMd: msg._skillMd ?? null,
      tool_calls: (msg.tool_calls ?? []).map((tc) => ({
        id: tc.id,
        name: tc.name,
        presentation: tc.presentation,
        input_json: tc.input_json ?? '',
        result: tc.result
          ? {
              tool_use_id: tc.result.tool_use_id,
              message_uuid: tc.result.message_uuid,
              session_id: tc.result.session_id,
              content: tc.result.content ?? '',
              file_path: tc.result.file_path ?? null,
              is_error: tc.result.is_error ? 1 : 0,
            }
          : null,
        subagent: tc.subagent
          ? {
              agent_id: tc.subagent.agent_id,
              agent_type: tc.subagent.agent_type ?? null,
              description: tc.subagent.description ?? null,
            }
          : null,
        workflow: tc.workflow ? projectCanonicalWorkflow(tc.workflow) : null,
      })),
    })),
    workflows: (detail.workflows ?? []).map(projectCanonicalWorkflow),
    summaries: (detail.summaries ?? []).map((sum) => ({
      id: String(sum.id),
      session_id: sum.session_id ?? '',
      timestamp: sum.timestamp ?? null,
      source: sum.source ?? '',
      content: sum.content ?? '',
      visibility: sum.visibility,
      input_tokens: sum.input_tokens ?? null,
      output_tokens: sum.output_tokens ?? null,
    })),
  };
}

let sharedCorpus;

before(() => {
  if (!existsSync(BIN_PATH)) {
    execFileSync('bash', [BUILD_SCRIPT], {
      cwd: REPO_ROOT,
      stdio: 'inherit',
    });
  }
  assert.equal(existsSync(BIN_PATH), true, 'compiled obelisk-scriptc binary must exist');
  sharedCorpus = seedMultiProviderFixtureCorpus();
});

test('Requirement 1: native/scriptc pins exact scriptc >= 0.5.1 (0.6.0) and binary reports scriptc 0.6.0', () => {
  const pkg = JSON.parse(readFileSync(join(SCRIPTC_DIR, 'package.json'), 'utf8'));
  const lock = JSON.parse(readFileSync(join(SCRIPTC_DIR, 'package-lock.json'), 'utf8'));
  const pinned = pkg?.devDependencies?.scriptc;

  assert.equal(typeof pinned, 'string', 'package.json must declare devDependencies.scriptc');
  assert.match(
    pinned,
    /^\d+\.\d+\.\d+$/,
    `scriptc version must be an exact semver pin without ^/~ ranges, got '${pinned}'`,
  );

  const [major, minor, patch] = pinned.split('.').map(Number);
  const meetsFloor =
    major > 0 || (major === 0 && (minor > 5 || (minor === 5 && patch >= 1)));
  assert.equal(meetsFloor, true, `pinned scriptc ${pinned} must be >= 0.5.1`);
  assert.equal(pinned, '0.6.0');

  assert.equal(
    lock?.packages?.['']?.devDependencies?.scriptc,
    pinned,
    'package-lock.json root entry must match pinned scriptc version',
  );
  assert.equal(
    lock?.packages?.['node_modules/scriptc']?.version,
    pinned,
    'package-lock.json resolved scriptc package must match exact pin',
  );

  const buildScriptText = readFileSync(BUILD_SCRIPT, 'utf8');
  assert.match(
    buildScriptText,
    /node_modules\/\.bin\/scriptc/,
    'build.sh must invoke local pinned node_modules/.bin/scriptc rather than an unpinned PATH binary',
  );

  const versionRes = runBin(['--version']);
  assert.equal(versionRes.status, 0);
  assert.match(versionRes.stdout.trim(), /scriptc 0\.6\.0/);

  const helpRes = runBin(['--headless', '--help']);
  assert.equal(helpRes.status, 0);
  assert.match(helpRes.stdout, /Usage: obelisk-scriptc --headless <subcommand>/);

  const unknownRes = runBin(['--headless', 'nonexistent-subcommand']);
  assert.equal(unknownRes.status, 1);
  assert.match(unknownRes.stderr, /unknown --headless subcommand/);
});

test('Requirement 2: read-only libsqlite3 enforces WAL pragmas and reads concurrently during an open BEGIN IMMEDIATE writer transaction without blocking or mutating DB', async () => {
  const dir = makeTempDir('scriptc-wal-concurrency-');
  const dbPath = join(dir, 'obelisk.sqlite');
  const writerDb = createWalDb(dbPath);

  writerDb
    .prepare(
      `
      INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      `,
    )
    .run(
      'committed-wal-session',
      'Committed Before Writer Lock',
      'wal-project',
      '2026-10-10T10:00:00.000Z',
      '2026-10-10T10:05:00.000Z',
      1,
      'claude',
    );

  const pragmas = runHeadlessJson(['pragmas', '--db', dbPath]);
  assert.equal(pragmas.busy_timeout, 250, 'read-only connection must configure busy_timeout = 250ms');
  assert.equal(pragmas.cache_size, -16384, 'read-only connection must bound cache_size to -16384 (~16 MiB)');
  assert.equal(
    typeof pragmas.mmap_size === 'number' && pragmas.mmap_size >= 0 && pragmas.mmap_size <= 67108864,
    true,
    `mmap_size must be non-negative and bounded to <= 64 MiB, got ${pragmas.mmap_size}`,
  );
  assert.equal(pragmas.query_only, 1, 'read-only connection must enforce PRAGMA query_only = 1');

  // Hold an uncommitted `BEGIN IMMEDIATE` write transaction in node:sqlite while spawning the native binary.
  writerDb.exec('BEGIN IMMEDIATE;');
  try {
    writerDb
      .prepare(
        `
        INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        `,
      )
      .run(
        'uncommitted-writer-session',
        'Uncommitted Writer Row',
        'wal-project',
        '2026-10-10T11:00:00.000Z',
        '2026-10-10T11:05:00.000Z',
        1,
        'claude',
      );

    const { stdout } = await execFileAsync(
      BIN_PATH,
      ['--headless', 'catalogue', '--db', dbPath],
      { cwd: REPO_ROOT, timeout: 5_000 },
    );
    const catalogueDuringWrite = JSON.parse(stdout);
    assert.deepEqual(
      catalogueDuringWrite.rows.map((row) => row.id),
      ['committed-wal-session'],
      'WAL reader must return committed snapshot without blocking on active BEGIN IMMEDIATE writer',
    );
  } finally {
    writerDb.exec('ROLLBACK;');
  }

  const remainingRows = writerDb.prepare('SELECT id FROM sessions ORDER BY id').all();
  assert.deepEqual(remainingRows.map((row) => row.id), ['committed-wal-session']);
  const integrity = writerDb.prepare('PRAGMA integrity_check').get();
  assert.equal(integrity.integrity_check, 'ok');
  writerDb.close();

  // Verify SQLITE_OPEN_READONLY never creates an empty SQLite file when `--db` points to a missing path.
  const missingDbPath = join(dir, 'must-not-be-created.sqlite');
  const missingRes = runBin(['--headless', 'pragmas', '--db', missingDbPath]);
  assert.equal(missingRes.status, 1);
  assert.equal(
    existsSync(missingDbPath),
    false,
    'read-only open must never create a database file on disk when missing',
  );
});

test('Requirement 3: every persisted session and subagent across claude, codex, kimi, and pi matches @obelisk/core assembleSessionDetail (ADR-0007 exact differential parity)', () => {
  const db = new DatabaseSync(sharedCorpus.dbPath, { readOnly: true });
  try {
    const allSessions = db
      .prepare('SELECT id, source, title FROM sessions ORDER BY source, id')
      .all();
    const sourcesSeen = new Set(allSessions.map((s) => s.source));
    assert.deepEqual(
      [...sourcesSeen].sort(),
      ['claude', 'codex', 'kimi', 'pi'],
      'fixture corpus must persist real sessions across all 4 built-in providers',
    );

    // Differential parity across EVERY persisted session across all 4 providers + edge-case session.
    for (const row of allSessions) {
      const coreDetail = loadCoreSessionDetail(db, row.id);
      const nativeDetail = runHeadlessJson(['session', row.id, '--db', sharedCorpus.dbPath]);

      assert.deepEqual(
        projectCanonicalDetail(nativeDetail),
        projectCanonicalDetail(coreDetail),
        `ADR-0007 session detail parity mismatch for session '${row.id}' (source=${row.source})`,
      );

      assert.equal(
        nativeDetail.messages.every((msg) => msg.visibility === 'visible'),
        true,
        `every assembled message in '${row.id}' must carry visibility === 'visible'`,
      );
    }

    // Differential parity across EVERY persisted subagent across providers.
    const allSubagents = db
      .prepare('SELECT agent_id, session_id FROM subagents ORDER BY agent_id')
      .all();
    assert.ok(
      allSubagents.length >= 2,
      'corpus must include persisted subagents from real provider fixtures and edge matrix',
    );
    for (const sa of allSubagents) {
      const coreSubDetail = loadCoreSubagentDetail(db, sa.agent_id);
      const nativeSubDetail = runHeadlessJson([
        'subagent',
        sa.agent_id,
        '--db',
        sharedCorpus.dbPath,
      ]);

      assert.deepEqual(
        projectCanonicalDetail(nativeSubDetail),
        projectCanonicalDetail(coreSubDetail),
        `ADR-0007 subagent detail parity mismatch for agent '${sa.agent_id}'`,
      );
      assert.equal(
        nativeSubDetail.messages.some((m) => m.text === 'inactiveSubagentSentinel99'),
        false,
        'inactive subagent messages must be excluded from subagent detail',
      );
    }

    // Explicitly verify Pi's checkpoint-fork & leaf-rewound inactive branches are stored in SQLite
    // as `visibility = 'inactive'` and completely excluded from assembled session detail.
    const piInactiveRows = db
      .prepare(
        "SELECT session_id, uuid, text FROM messages WHERE source = 'pi' AND visibility = 'inactive'",
      )
      .all();
    assert.ok(
      piInactiveRows.length >= 2,
      'Pi fixtures must persist inactive branch messages in SQLite',
    );
    assert.equal(
      piInactiveRows.some((r) => r.text === 'piForkInactiveUserSentinel99'),
      true,
      'branched harness-checkpoint-fork fixture must persist its superseded branch as inactive',
    );

    const piInactiveSessionIds = [...new Set(piInactiveRows.map((r) => r.session_id))];
    for (const piSessionId of piInactiveSessionIds) {
      const piDetail = runHeadlessJson(['session', piSessionId, '--db', sharedCorpus.dbPath]);
      const visibleUuids = new Set(piDetail.messages.map((m) => m.uuid));
      for (const inactiveRow of piInactiveRows.filter((r) => r.session_id === piSessionId)) {
        assert.equal(
          visibleUuids.has(inactiveRow.uuid),
          false,
          `Pi inactive message ${inactiveRow.uuid} (${inactiveRow.text}) must be excluded from session detail`,
        );
      }
    }

    // Explicitly verify every ADR-0007 assembly construct on the edge-case session.
    const edgeDetail = runHeadlessJson(['session', EDGE_SESSION_ID, '--db', sharedCorpus.dbPath]);
    assert.deepEqual(
      edgeDetail.messages.map((m) => m.uuid),
      [
        'edge-01-user-open',
        'edge-02-parent',
        'edge-04-skill-call',
        'edge-05-tools-a',
        'edge-06-meta-visible',
        'edge-09-final-text',
        'edge-10-tail-think-a',
      ],
      'attached :think blocks, omitted tool_result rows, folded skill_instructions, merged tool_use rows, subagent rows, and inactive/hidden rows must collapse to the exact canonical UUID sequence',
    );

    const parentMsg = edgeDetail.messages.find((m) => m.uuid === 'edge-02-parent');
    assert.equal(
      parentMsg._thinking,
      'First :think block attached directly to parent.\n\nSecond :think block attached directly to parent.',
      ':think child messages must attach to their non-thinking assistant parent even at identical timestamps',
    );
    assert.equal(parentMsg.turn_duration_ms, 1850);

    const skillMsg = edgeDetail.messages.find((m) => m.uuid === 'edge-04-skill-call');
    assert.equal(
      skillMsg._thinking,
      'Sequential thinking step alpha.\n\nSequential thinking step beta.',
      'consecutive assistant thinking blocks must merge onto the following assistant message',
    );
    assert.equal(
      skillMsg._skillMd,
      '# Adapter Review Skill\nVerify canonical transcript conformance before delivery.',
      'skill_instructions message following a skill tool_use must fold into _skillMd',
    );
    assert.equal(skillMsg.tool_calls.length, 1, 'skill-only tool_use must not merge subsequent tool_use turns');
    assert.equal(skillMsg.tool_calls[0].presentation, 'skill');
    assert.equal(skillMsg.tool_calls[0].result.content, 'Launching skill: adapter-review');

    const toolsMsg = edgeDetail.messages.find((m) => m.uuid === 'edge-05-tools-a');
    assert.deepEqual(
      toolsMsg.tool_calls.map((tc) => tc.name),
      ['Edit', 'Bash', 'Task', 'AgentScript'],
      'tool_calls must preserve tc.rowid insertion order rather than alphabetical (session_id, name) index order',
    );
    assert.equal(toolsMsg.tool_calls[1].result.is_error, 1);
    assert.equal(toolsMsg.tool_calls[2].subagent.agent_id, EDGE_SUBAGENT_ID);
    assert.equal(toolsMsg.tool_calls[2].subagent.agent_type, 'Explore');
    assert.equal(toolsMsg.tool_calls[3].workflow.run_id, 'wf-run-1');
    assert.equal(toolsMsg.tool_calls[3].workflow.agents.length, 2);

    const metaMsg = edgeDetail.messages.find((m) => m.uuid === 'edge-06-meta-visible');
    assert.equal(metaMsg.is_meta, 1, 'visible is_meta = 1 message remains present in session detail');

    const tailThink = edgeDetail.messages.find((m) => m.uuid === 'edge-10-tail-think-a');
    assert.equal(tailThink.content_type, 'thinking');
    assert.equal(
      tailThink.text,
      'Trailing standalone thinking part one.\n\nTrailing standalone thinking part two.',
      'trailing consecutive thinking blocks without a following assistant turn must merge into one thinking message',
    );

    assert.deepEqual(
      edgeDetail.summaries.map((s) => s.id),
      ['sum-edge-visible'],
      'only visible summaries may appear in session detail',
    );
  } finally {
    db.close();
  }
});

test('Requirement 3 (ADR-0007 static gate): native/scriptc session-detail.ts and diff-format.ts contain zero provider-name branching', () => {
  for (const relFile of ['src/session-detail.ts', 'src/diff-format.ts']) {
    const sourceText = readFileSync(join(SCRIPTC_DIR, relFile), 'utf8');
    assert.doesNotMatch(
      sourceText,
      /\b(claude|codex|kimi|pi)\b/i,
      `${relFile} must never branch on or mention provider names (ADR-0007)`,
    );
  }
});

test('Requirement 4: catalogue ordering, source/project/titled/quiet filters, hybrid search, messages_fts search resilience, and unified diff timeline', () => {
  const db = new DatabaseSync(sharedCorpus.dbPath, { readOnly: true });
  try {
    // 1. Catalogue ordering: `COALESCE(ended_at, started_at) DESC, id DESC`.
    const expectedOrder = db
      .prepare(
        'SELECT id, title, source, project FROM sessions ORDER BY COALESCE(ended_at, started_at) DESC, id DESC',
      )
      .all();
    const expectedQuietCount = expectedOrder.filter(
      (r) => r.title === null || r.title === '',
    ).length;

    const catalogueAll = runHeadlessJson(['catalogue', '--db', sharedCorpus.dbPath]);
    assert.deepEqual(
      catalogueAll.rows.map((r) => r.id),
      expectedOrder.map((r) => r.id),
      'catalogue must sort by COALESCE(ended_at, started_at) DESC, id DESC',
    );
    assert.equal(catalogueAll.total, expectedOrder.length);
    assert.equal(catalogueAll.quietTotal, expectedQuietCount);

    // Ascending order & limit/offset pagination.
    const catalogueAsc = runHeadlessJson([
      'catalogue',
      '--asc',
      '--limit',
      '3',
      '--offset',
      '1',
      '--db',
      sharedCorpus.dbPath,
    ]);
    const expectedAscSlice = [...expectedOrder].reverse().slice(1, 4);
    assert.deepEqual(
      catalogueAsc.rows.map((r) => r.id),
      expectedAscSlice.map((r) => r.id),
    );

    // 2. `--source` filter + `sources` summary endpoint.
    const sourcesSummary = runHeadlessJson(['sources', '--db', sharedCorpus.dbPath]);
    assert.deepEqual(
      sourcesSummary.map((s) => s.source).sort(),
      ['claude', 'codex', 'kimi', 'pi'],
    );
    for (const src of ['claude', 'codex', 'kimi', 'pi']) {
      const bySource = runHeadlessJson([
        'catalogue',
        '--source',
        src,
        '--db',
        sharedCorpus.dbPath,
      ]);
      const expectedForSource = expectedOrder.filter((r) => r.source === src);
      assert.deepEqual(
        bySource.rows.map((r) => r.id),
        expectedForSource.map((r) => r.id),
        `catalogue --source ${src} must return exact provider sessions`,
      );
      assert.equal(
        sourcesSummary.find((s) => s.source === src).session_count,
        expectedForSource.length,
      );
    }

    // 3. `--project` filter + `projects` summary endpoint.
    const projectsSummary = runHeadlessJson(['projects', '--db', sharedCorpus.dbPath]);
    assert.equal(
      projectsSummary.some((p) => p.project === 'edge-project' && p.session_count === 1),
      true,
    );
    const byProject = runHeadlessJson([
      'catalogue',
      '--project',
      'edge-project',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.deepEqual(
      byProject.rows.map((r) => r.id),
      [EDGE_SESSION_ID],
      'catalogue --project must filter sessions to the selected project',
    );

    // 4. `--titled` vs `--quiet` filtering.
    assert.ok(expectedQuietCount > 0, 'corpus must include untitled quiet sessions');
    assert.ok(
      expectedOrder.length - expectedQuietCount > 0,
      'corpus must include titled sessions',
    );
    const titledOnly = runHeadlessJson(['catalogue', '--titled', '--db', sharedCorpus.dbPath]);
    const quietOnly = runHeadlessJson(['catalogue', '--quiet', '--db', sharedCorpus.dbPath]);
    assert.equal(
      titledOnly.rows.every((r) => typeof r.title === 'string' && r.title.length > 0),
      true,
    );
    assert.equal(
      quietOnly.rows.every((r) => r.title === null || r.title === ''),
      true,
    );
    assert.equal(quietOnly.total, expectedQuietCount);
    assert.equal(titledOnly.total + quietOnly.total, catalogueAll.total);

    const conflictingFlags = runBin([
      '--headless',
      'catalogue',
      '--quiet',
      '--titled',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.equal(conflictingFlags.status, 1);

    // 5. Hybrid `catalogue --search`: matches FTS message content, session title, and git_branch.
    const catByMessageBody = runHeadlessJson([
      'catalogue',
      '--search',
      'migration note',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.equal(
      catByMessageBody.rows.some((r) => r.id === 'd2510000-0000-4000-8000-000000000001'),
      true,
      'catalogue --search must find sessions via messages_fts body hits',
    );

    const catByTitle = runHeadlessJson([
      'catalogue',
      '--search',
      'obelisk fixture capture',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.deepEqual(
      catByTitle.rows.map((r) => r.id),
      ['e3d532d5-1980-4b10-92dc-34bd2af2ea8f'],
      'catalogue --search must find sessions by title',
    );

    const catByBranch = runHeadlessJson([
      'catalogue',
      '--search',
      'feat/scriptc-viewer',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.deepEqual(
      catByBranch.rows.map((r) => r.id),
      [EDGE_SESSION_ID],
      'catalogue --search must find sessions by git_branch',
    );

    // 6. `search <query>`: FTS5 ranking, snippet markers, and `is_meta = 0` & `visibility = 'visible'` gates.
    const kangarooHits = runHeadlessJson([
      'search',
      'uniqueKangarooToken',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.equal(
      kangarooHits.length,
      3,
      'expected 3 visible non-meta hits mentioning uniqueKangarooToken',
    );
    assert.equal(
      kangarooHits[0].uuid,
      'edge-02-parent',
      'message with higher term frequency must rank first under FTS5 BM25 ORDER BY rank',
    );
    assert.ok(kangarooHits[0].rank <= kangarooHits[1].rank);
    assert.match(
      kangarooHits[0].snippet_text,
      /\[uniqueKangarooToken\]/,
      'search hits must include bracketed FTS5 snippet highlights',
    );
    assert.equal(
      kangarooHits.every((h) => h.is_meta === 0 && h.visibility === 'visible'),
      true,
    );

    // Verify `is_meta = 1`, `visibility = 'inactive'`, and `visibility = 'hidden'` never leak into FTS search.
    for (const excludedToken of [
      'metaOnlyReminderSentinelXyz99',
      'inactiveBranchSentinelUnicorn99',
      'hiddenEnvelopeSentinelDragon99',
      'inactiveSubagentSentinel99',
      'piForkInactiveUserSentinel99',
      'piForkInactiveAssistantSentinel99',
    ]) {
      const hits = runHeadlessJson(['search', excludedToken, '--db', sharedCorpus.dbPath]);
      assert.deepEqual(
        hits,
        [],
        `search must exclude non-retrievable or non-visible token '${excludedToken}'`,
      );
    }

    // Verify `buildSafeFtsQuery` resilience on FTS5 syntax traps (hyphens, unclosed quotes, punctuation).
    const hyphenAdapterHits = runHeadlessJson([
      'search',
      'adapter-review',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.ok(
      hyphenAdapterHits.some((h) => h.session_id === EDGE_SESSION_ID),
      'hyphenated query adapter-review must succeed via buildSafeFtsQuery without FTS5 column-negation error',
    );

    const hyphenPatchHits = runHeadlessJson([
      'search',
      'apply-patch',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.ok(hyphenPatchHits.length >= 1, 'hyphenated query apply-patch must succeed');

    const hyphenPiHits = runHeadlessJson([
      'search',
      'real-pi-tool-result',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.ok(hyphenPiHits.some((h) => h.source === 'pi'));

    const unclosedQuoteHits = runHeadlessJson([
      'search',
      '"unclosed uniqueKangarooToken',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.ok(
      unclosedQuoteHits.some((h) => h.session_id === EDGE_SESSION_ID),
      'stray unclosed double quote must fall back safely via buildSafeFtsQuery',
    );

    const purePunctuationHits = runHeadlessJson([
      'search',
      '*** ??? () ""',
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.deepEqual(
      purePunctuationHits,
      [],
      'punctuation-only query must return empty array cleanly without throwing',
    );

    // 7. `timeline <id>`: unified Edit diffs, Codex `*** Begin Patch` preservation, `isError`, `subagentId`, `referencedPath`.
    const edgeTimeline = runHeadlessJson([
      'timeline',
      EDGE_SESSION_ID,
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.equal(edgeTimeline.session.id, EDGE_SESSION_ID);
    assert.equal(edgeTimeline.rows[0].badge, 'SUMMARY');

    const skillTimelineRow = edgeTimeline.rows.find((r) => r.uuid === 'edge-04-skill-call');
    assert.equal(skillTimelineRow.badge, 'SKILL');
    assert.match(skillTimelineRow.detailText, /## Skill Instructions/);
    assert.match(skillTimelineRow.detailText, /## Tool: Skill \[skill\]/);

    const toolsTimelineRow = edgeTimeline.rows.find((r) => r.uuid === 'edge-05-tools-a');
    assert.equal(toolsTimelineRow.isError, true, 'failing Bash tool must flag timeline row isError: true');
    assert.equal(toolsTimelineRow.subagentId, EDGE_SUBAGENT_ID);
    assert.equal(toolsTimelineRow.referencedPath, sharedCorpus.widgetPath);
    assert.match(toolsTimelineRow.preview, /^\[ERROR\] /);
    assert.match(toolsTimelineRow.detailText, /--- a\/.*widget\.ts/);
    assert.match(toolsTimelineRow.detailText, /\+\+\+ b\/.*widget\.ts/);
    assert.match(toolsTimelineRow.detailText, /@@ -1,2 \+1,2 @@ \(\+1 \/ -1\)/);
    assert.match(toolsTimelineRow.detailText, /-const count = 1;/);
    assert.match(toolsTimelineRow.detailText, /\+const count = 2;/);
    assert.match(toolsTimelineRow.detailText, /## Tool: Bash \[ERROR\]/);
    assert.match(toolsTimelineRow.detailText, /### Output \[ERROR\]/);

    const metaTimelineRow = edgeTimeline.rows.find((r) => r.uuid === 'edge-06-meta-visible');
    assert.equal(metaTimelineRow.badge, 'META');

    const codexPatchTimeline = runHeadlessJson([
      'timeline',
      CODEX_APPLY_PATCH_SESSION_ID,
      '--db',
      sharedCorpus.dbPath,
    ]);
    assert.equal(codexPatchTimeline.rows.length, 1);
    assert.equal(codexPatchTimeline.rows[0].referencedPath, 'example.txt');
    assert.match(codexPatchTimeline.rows[0].detailText, /\*\*\* Begin Patch/);
    assert.match(codexPatchTimeline.rows[0].detailText, /\*\*\* Update File: example\.txt/);
    assert.match(codexPatchTimeline.rows[0].detailText, /\*\*\* End Patch/);
  } finally {
    db.close();
  }
});

test('Requirement 5: memories list + detail supports both stock schema.sql (file-backed markdown) and extended sync-ready schema (inline body + updated_at)', () => {
  // Part A: Stock `schema.sql` `memories` table (no `body` or `updated_at` columns).
  const memories = runHeadlessJson(['memories', '--db', sharedCorpus.dbPath]);
  assert.deepEqual(
    memories.map((m) => m.id),
    ['mem-active-file', 'mem-archived-file', 'mem-missing-file'],
    'memories must return active and archived rows ordered by created_at DESC, id DESC',
  );

  const activeMem = memories[0];
  assert.equal(activeMem.body, sharedCorpus.activeMemoryBody);
  assert.equal(activeMem.body_source, 'file');
  assert.equal(activeMem.updated_at, '2026-10-02T10:00:00.000Z');
  assert.equal(activeMem.deleted_at, null);
  assert.equal(activeMem.session_id, EDGE_SESSION_ID);
  assert.equal(activeMem.session_title, 'ADR-0007 Edge Matrix Session');
  assert.deepEqual(activeMem.anchors, ['src/widget.ts', 'packages/core/src/schema.sql']);

  const archivedMem = memories[1];
  assert.equal(archivedMem.body, sharedCorpus.archivedMemoryBody);
  assert.equal(archivedMem.body_source, 'file');
  assert.equal(archivedMem.deleted_at, '2026-10-03T15:30:00.000Z');
  assert.equal(archivedMem.deleted_reason, 'superseded by mem-active-file');
  assert.equal(
    archivedMem.updated_at,
    '2026-10-03T15:30:00.000Z',
    'stock archived memory must derive updated_at from COALESCE(deleted_at, created_at) without mutating DB',
  );

  const missingMem = memories[2];
  assert.equal(missingMem.body, null);
  assert.equal(
    missingMem.body_source,
    'missing',
    'missing local markdown file must degrade safely to body: null, body_source: missing',
  );

  // Confirm stock schema columns were never altered by read-only queries.
  const stockDb = new DatabaseSync(sharedCorpus.dbPath, { readOnly: true });
  try {
    const stockCols = stockDb
      .prepare('PRAGMA table_info(memories)')
      .all()
      .map((c) => c.name);
    assert.equal(stockCols.includes('body'), false);
    assert.equal(stockCols.includes('updated_at'), false);
  } finally {
    stockDb.close();
  }

  // Part B: Extended sync-ready `memories` schema (`body TEXT`, `updated_at TEXT` columns added).
  const syncDir = makeTempDir('scriptc-sync-memories-');
  const syncDbPath = join(syncDir, 'obelisk.sqlite');
  const localFallbackFile = join(syncDir, 'local-fallback.md');
  writeFileSync(localFallbackFile, '# Local Fallback Body\n', 'utf8');

  const syncDb = createWalDb(syncDbPath);
  syncDb.exec('ALTER TABLE memories ADD COLUMN body TEXT;');
  syncDb.exec('ALTER TABLE memories ADD COLUMN updated_at TEXT;');

  const insertSyncMem = syncDb.prepare(`
    INSERT INTO memories (
      id, session_id, project, path, anchors, summary,
      created_at, deleted_at, body, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  `);
  insertSyncMem.run(
    'mem-remote-synced',
    null,
    'synced-project',
    '/Users/remote-laptop/.obelisk/recap/unavailable-on-this-machine.md',
    JSON.stringify(['native/scriptc/src/db-queries.ts']),
    'Inline replicated memory from another device',
    '2026-11-10T12:00:00.000Z',
    null,
    '# Replicated Memory\n\nAvailable inline without local file.',
    '2026-11-15T18:45:00.000Z',
  );
  insertSyncMem.run(
    'mem-local-fallback',
    null,
    'synced-project',
    localFallbackFile,
    '[]',
    'Extended schema row with NULL inline body falling back to local path',
    '2026-11-09T12:00:00.000Z',
    null,
    null,
    null,
  );
  syncDb.close();

  const syncedMemories = runHeadlessJson(['memories', '--db', syncDbPath]);
  assert.deepEqual(
    syncedMemories.map((m) => m.id),
    ['mem-remote-synced', 'mem-local-fallback'],
  );

  assert.equal(
    syncedMemories[0].body,
    '# Replicated Memory\n\nAvailable inline without local file.',
  );
  assert.equal(syncedMemories[0].body_source, 'inline');
  assert.equal(syncedMemories[0].updated_at, '2026-11-15T18:45:00.000Z');

  assert.equal(syncedMemories[1].body, '# Local Fallback Body\n');
  assert.equal(syncedMemories[1].body_source, 'file');
  assert.equal(syncedMemories[1].updated_at, '2026-11-09T12:00:00.000Z');
});

test('Requirement 6: OBELISK_HOME / OBELISK_USE_XDG=1 path precedence, .metadata_never_index guard, obelisk --build trigger, and safe file reveal allowlist', () => {
  // 1. Path resolution precedence (`OBELISK_HOME` absolute, `~/...`, invalid relative, clean XDG, and legacy `~/.obelisk` precedence).
  const cleanHome = makeTempDir('scriptc-home-clean-');
  const explicitCustomDir = makeTempDir('scriptc-custom-obelisk-home-');

  const absPaths = runHeadlessJson(['paths'], {
    env: {
      HOME: cleanHome,
      OBELISK_HOME: explicitCustomDir,
      OBELISK_USE_XDG: '1',
    },
  });
  assert.equal(absPaths.layout, 'custom');
  assert.equal(absPaths.configDir, explicitCustomDir);
  assert.equal(absPaths.dataDir, explicitCustomDir);
  assert.equal(absPaths.dbPath, join(explicitCustomDir, 'obelisk.sqlite'));
  assert.equal(absPaths.spotlightMarkerPath, join(explicitCustomDir, '.metadata_never_index'));

  const tildePaths = runHeadlessJson(['paths'], {
    env: {
      HOME: cleanHome,
      OBELISK_HOME: '~/custom-tilde-obelisk',
      OBELISK_USE_XDG: undefined,
    },
  });
  assert.equal(tildePaths.layout, 'custom');
  assert.equal(tildePaths.dataDir, join(cleanHome, 'custom-tilde-obelisk'));

  const relHomeRes = runBin(['--headless', 'paths'], {
    env: {
      HOME: cleanHome,
      OBELISK_HOME: 'relative-obelisk-dir',
    },
  });
  assert.equal(relHomeRes.status, 1, 'relative OBELISK_HOME must fail with exit code 1');
  assert.match(relHomeRes.stderr, /OBELISK_HOME must be an absolute path or begin with ~/);

  const xdgCleanPaths = runHeadlessJson(['paths'], {
    env: {
      HOME: cleanHome,
      OBELISK_HOME: undefined,
      OBELISK_USE_XDG: '1',
      XDG_CONFIG_HOME: undefined,
      XDG_DATA_HOME: undefined,
    },
  });
  assert.equal(xdgCleanPaths.layout, 'xdg');
  assert.equal(xdgCleanPaths.configDir, join(cleanHome, '.config', 'obelisk'));
  assert.equal(xdgCleanPaths.dataDir, join(cleanHome, '.local', 'share', 'obelisk'));

  const customXdgConfig = join(cleanHome, 'xdg-cfg');
  const customXdgData = join(cleanHome, 'xdg-data');
  const xdgOverridePaths = runHeadlessJson(['paths'], {
    env: {
      HOME: cleanHome,
      OBELISK_HOME: undefined,
      OBELISK_USE_XDG: '1',
      XDG_CONFIG_HOME: customXdgConfig,
      XDG_DATA_HOME: customXdgData,
    },
  });
  assert.equal(xdgOverridePaths.layout, 'xdg');
  assert.equal(xdgOverridePaths.configDir, join(customXdgConfig, 'obelisk'));
  assert.equal(xdgOverridePaths.dataDir, join(customXdgData, 'obelisk'));

  // When `~/.obelisk` already exists, legacy layout takes precedence even if `OBELISK_USE_XDG=1`.
  const legacyHome = makeTempDir('scriptc-home-legacy-');
  mkdirSync(join(legacyHome, '.obelisk'), { recursive: true });
  const legacyPrecedencePaths = runHeadlessJson(['paths'], {
    env: {
      HOME: legacyHome,
      OBELISK_HOME: undefined,
      OBELISK_USE_XDG: '1',
    },
  });
  assert.equal(
    legacyPrecedencePaths.layout,
    'legacy',
    'existing ~/.obelisk must take precedence over OBELISK_USE_XDG=1',
  );
  assert.equal(legacyPrecedencePaths.dataDir, join(legacyHome, '.obelisk'));

  // 2. Settings: `.metadata_never_index` creation & `obelisk --build` subprocess execution.
  const settingsHome = makeTempDir('scriptc-settings-home-');
  const settingsDb = createWalDb(join(settingsHome, 'obelisk.sqlite'));
  settingsDb.close();
  writeFileSync(
    join(settingsHome, 'settings.json'),
    JSON.stringify({
      editorScheme: 'cursor',
      autoRefresh: false,
      providerRoots: {
        claude: [join(settingsHome, 'claude-projects')],
      },
    }),
    'utf8',
  );

  const initialSettings = runHeadlessJson(['settings'], {
    env: { OBELISK_HOME: settingsHome },
  });
  assert.equal(initialSettings.settings.spotlightExcluded, false);
  assert.equal(initialSettings.settings.dbExists, true);
  assert.equal(initialSettings.settings.editorScheme, 'cursor');
  assert.equal(initialSettings.settings.autoRefresh, false);
  assert.equal(initialSettings.settings.configuredRootsCount, 1);

  const guardedSettings = runHeadlessJson(['settings', '--ensure-spotlight-guard'], {
    env: { OBELISK_HOME: settingsHome },
  });
  assert.equal(guardedSettings.spotlightEnsured, true);
  assert.equal(guardedSettings.settings.spotlightExcluded, true);
  assert.equal(
    existsSync(join(settingsHome, '.metadata_never_index')),
    true,
    '--ensure-spotlight-guard must create .metadata_never_index inside dataDir',
  );

  const mockCliDir = makeTempDir('scriptc-mock-cli-');
  const mockCliBin = join(mockCliDir, 'mock-obelisk-cli.sh');
  const buildArgsLog = join(mockCliDir, 'invoked.json');
  writeFileSync(
    mockCliBin,
    [
      '#!/usr/bin/env bash',
      'set -euo pipefail',
      `printf '{"args":["%s"],"obeliskHome":"%s"}\\n' "$*" "\${OBELISK_HOME:-}" > "${buildArgsLog}"`,
      'echo "mock obelisk --build indexed 7 sessions"',
    ].join('\n') + '\n',
    'utf8',
  );
  chmodSync(mockCliBin, 0o755);

  const buildResult = runHeadlessJson(
    ['settings', '--trigger-build', '--wait-build-ms', '5000'],
    {
      env: {
        OBELISK_HOME: settingsHome,
        OBELISK_CLI_BIN: mockCliBin,
      },
    },
  );
  assert.equal(buildResult.buildTriggered, true);
  assert.equal(buildResult.buildStatus.state, 2, 'completed build must report OB_BUILD_SUCCEEDED (2)');
  assert.equal(buildResult.buildStatus.exitCode, 0);
  assert.match(buildResult.buildStatus.output, /mock obelisk --build indexed 7 sessions/);

  const invokedRecord = JSON.parse(readFileSync(buildArgsLog, 'utf8'));
  assert.deepEqual(invokedRecord.args, ['--build']);
  assert.equal(invokedRecord.obeliskHome, settingsHome);

  // 3. Safe file reveal (`OBELISK_TEST_REVEAL_LOG`): allow in-root regular file; deny out-of-root,
  // symlinks escaping allowlist root, and `.app` bundle paths.
  const revealDir = makeTempDir('scriptc-reveal-');
  const revealLog = join(revealDir, 'revealed.log');
  const outsideDir = makeTempDir('scriptc-outside-root-');
  const outsideSecret = join(outsideDir, 'outside-secret.txt');
  writeFileSync(outsideSecret, 'outside secret', 'utf8');

  // Symlink inside `edgeWorkspaceDir` pointing outside the allowlist root.
  const escapingSymlink = join(sharedCorpus.edgeWorkspaceDir, 'src', 'escape-symlink.ts');
  symlinkSync(outsideSecret, escapingSymlink);

  // `.app` bundle directory and executable inside `edgeWorkspaceDir`, plus a regular-named symlink to it.
  const appBundleExec = join(
    sharedCorpus.edgeWorkspaceDir,
    'Malicious.app',
    'Contents',
    'MacOS',
    'launcher',
  );
  mkdirSync(dirname(appBundleExec), { recursive: true });
  writeFileSync(appBundleExec, '#!/bin/sh\necho pwned\n', 'utf8');
  const symlinkToAppBundle = join(sharedCorpus.edgeWorkspaceDir, 'src', 'innocent-looking.txt');
  symlinkSync(appBundleExec, symlinkToAppBundle);

  // 3a. Allowed regular file within session `cwd` / `project_path` (resolved from relative path).
  const allowedReveal = runHeadlessJson(
    [
      'reveal',
      '--path',
      'src/widget.ts',
      '--session',
      EDGE_SESSION_ID,
      '--db',
      sharedCorpus.dbPath,
    ],
    { env: { OBELISK_TEST_REVEAL_LOG: revealLog } },
  );
  const expectedRealWidget = realpathSync(sharedCorpus.widgetPath);
  assert.deepEqual(allowedReveal, {
    allowed: true,
    resolvedPath: expectedRealWidget,
    revealed: true,
  });
  assert.deepEqual(
    readFileSync(revealLog, 'utf8').trim().split('\n'),
    [expectedRealWidget],
    'OBELISK_TEST_REVEAL_LOG must record the exact realpath of the revealed file',
  );

  // 3b. Denied out-of-root absolute path and `..` traversal path.
  for (const deniedCandidate of [outsideSecret, '../../outside-secret.txt']) {
    const deniedOut = runHeadlessJson(
      [
        'reveal',
        '--path',
        deniedCandidate,
        '--session',
        EDGE_SESSION_ID,
        '--db',
        sharedCorpus.dbPath,
      ],
      { env: { OBELISK_TEST_REVEAL_LOG: revealLog } },
    );
    assert.deepEqual(
      deniedOut,
      { allowed: false, resolvedPath: null, revealed: false },
      `out-of-root path '${deniedCandidate}' must be denied`,
    );
  }

  // 3c. Denied symlink inside allowlist root whose realpath escapes outside allowlist roots.
  const deniedSymlink = runHeadlessJson(
    [
      'reveal',
      '--path',
      'src/escape-symlink.ts',
      '--session',
      EDGE_SESSION_ID,
      '--db',
      sharedCorpus.dbPath,
    ],
    { env: { OBELISK_TEST_REVEAL_LOG: revealLog } },
  );
  assert.deepEqual(
    deniedSymlink,
    { allowed: false, resolvedPath: null, revealed: false },
    'symlink pointing outside session allowlist roots must be denied',
  );

  // 3d. Denied `.app` bundle path, file inside `.app`, and symlink resolving into `.app`.
  for (const appCandidate of [
    'Malicious.app',
    'Malicious.app/Contents/MacOS/launcher',
    'src/innocent-looking.txt',
  ]) {
    const deniedApp = runHeadlessJson(
      [
        'reveal',
        '--path',
        appCandidate,
        '--session',
        EDGE_SESSION_ID,
        '--db',
        sharedCorpus.dbPath,
      ],
      { env: { OBELISK_TEST_REVEAL_LOG: revealLog } },
    );
    assert.deepEqual(
      deniedApp,
      { allowed: false, resolvedPath: null, revealed: false },
      `.app bundle path or symlink '${appCandidate}' must be denied to prevent bundle execution hazard`,
    );
  }

  // Confirm none of the denied calls appended anything to `revealLog`.
  assert.deepEqual(
    readFileSync(revealLog, 'utf8').trim().split('\n'),
    [expectedRealWidget],
    'denied reveal attempts must never invoke native reveal',
  );
});
