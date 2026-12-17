// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { asJsonObject, getJsonString, parseJsonSafe } from './json-safe.js';
import type {
  AssembledMessage,
  AssembledSessionDetail,
  AssembledSummary,
  AssembledToolCall,
  AssembledWorkflow,
  FormattedTimelineRow,
  SettingsSnapshot,
  SyncReadyMemoryRecord,
} from './types.js';

function formatBytes(bytes: number): string {
  const abs = bytes < 0 ? 0 : bytes;
  if (abs < 1024) {
    return `${abs} B`;
  }
  const kb = abs / 1024;
  if (kb < 1024) {
    return `${kb.toFixed(1)} KB`;
  }
  const mb = kb / 1024;
  if (mb < 1024) {
    return `${mb.toFixed(1)} MB`;
  }
  const gb = mb / 1024;
  return `${gb.toFixed(2)} GB`;
}

function formatDurationMs(ms: number | null): string | null {
  if (ms === null || !Number.isFinite(ms) || ms < 0) {
    return null;
  }
  if (ms < 1000) {
    return `${Math.round(ms)}ms`;
  }
  const sec = ms / 1000;
  if (sec < 60) {
    return `${sec.toFixed(1)}s`;
  }
  const mins = Math.floor(sec / 60);
  const remSec = Math.round(sec - mins * 60);
  return `${mins}m ${remSec}s`;
}

function formatShortTimestamp(ts: string | null): string | null {
  if (ts === null || ts.trim().length === 0) {
    return null;
  }
  // Canonical ISO YYYY-MM-DDTHH:mm:ss(.sss)Z -> compact YYYY-MM-DD HH:mm:ss
  if (ts.length >= 19 && ts[10] === 'T') {
    return `${ts.slice(0, 10)} ${ts.slice(11, 19)}`;
  }
  return ts;
}

function collapsePreview(text: string, maxLen = 140): string {
  const collapsed = text.replace(/\s+/g, ' ').trim();
  if (collapsed.length <= maxLen) {
    return collapsed;
  }
  return `${collapsed.slice(0, maxLen - 1)}…`;
}

export function formatEditUnifiedDiff(
  oldStr: string,
  newStr: string,
  filePath?: string | null,
): string {
  const rawPath =
    typeof filePath === 'string' && filePath.trim().length > 0 ? filePath.trim() : 'file';
  const cleanPath = rawPath.startsWith('/') ? rawPath.slice(1) : rawPath;

  const oldLines: string[] = oldStr.length === 0 && newStr.length > 0 ? [] : oldStr.split('\n');
  const newLines: string[] = newStr.length === 0 && oldStr.length > 0 ? [] : newStr.split('\n');

  let prefix = 0;
  while (
    prefix < oldLines.length
    && prefix < newLines.length
    && oldLines[prefix] === newLines[prefix]
  ) {
    prefix += 1;
  }

  let suffix = 0;
  while (
    suffix < oldLines.length - prefix
    && suffix < newLines.length - prefix
    && oldLines[oldLines.length - 1 - suffix] === newLines[newLines.length - 1 - suffix]
  ) {
    suffix += 1;
  }

  const maxContext = 3;
  const ctxBefore = prefix < maxContext ? prefix : maxContext;
  const ctxAfter = suffix < maxContext ? suffix : maxContext;

  const oldChangeEnd = oldLines.length - suffix;
  const newChangeEnd = newLines.length - suffix;
  const delCount = oldChangeEnd - prefix;
  const addCount = newChangeEnd - prefix;

  const oldHunkStartIdx = prefix - ctxBefore;
  const newHunkStartIdx = prefix - ctxBefore;
  const oldHunkCount = ctxBefore + delCount + ctxAfter;
  const newHunkCount = ctxBefore + addCount + ctxAfter;

  const oldStartLine = oldHunkCount === 0 ? 0 : oldHunkStartIdx + 1;
  const newStartLine = newHunkCount === 0 ? 0 : newHunkStartIdx + 1;

  const out: string[] = [
    `--- a/${cleanPath}`,
    `+++ b/${cleanPath}`,
    `@@ -${oldStartLine},${oldHunkCount} +${newStartLine},${newHunkCount} @@ (+${addCount} / -${delCount})`,
  ];

  for (let i = oldHunkStartIdx; i < prefix; i += 1) {
    out.push(` ${oldLines[i]}`);
  }
  for (let i = prefix; i < oldChangeEnd; i += 1) {
    out.push(`-${oldLines[i]}`);
  }
  for (let i = prefix; i < newChangeEnd; i += 1) {
    out.push(`+${newLines[i]}`);
  }
  for (let i = oldChangeEnd; i < oldChangeEnd + ctxAfter; i += 1) {
    out.push(` ${oldLines[i]}`);
  }

  return out.join('\n');
}

function extractPatchText(parsedInput: unknown, obj: Record<string, unknown> | null, rawJson: string | null): string | null {
  if (typeof parsedInput === 'string' && parsedInput.includes('*** Begin Patch')) {
    return parsedInput;
  }
  if (obj !== null) {
    const candidateKeys = ['patch', 'input', 'diff', 'patchText'];
    for (let i = 0; i < candidateKeys.length; i += 1) {
      const val = getJsonString(obj, candidateKeys[i]);
      if (val !== null && val.includes('*** Begin Patch')) {
        return val;
      }
    }
  }
  if (rawJson !== null && rawJson.includes('*** Begin Patch')) {
    return rawJson;
  }
  return null;
}

function extractPathFromPatch(patchText: string): string | null {
  const lines = patchText.split('\n');
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i].trim();
    if (line.startsWith('*** Update File:')) {
      const p = line.slice('*** Update File:'.length).trim();
      if (p.length > 0) {
        return p;
      }
    }
    if (line.startsWith('*** Add File:')) {
      const p = line.slice('*** Add File:'.length).trim();
      if (p.length > 0) {
        return p;
      }
    }
  }
  return null;
}

function extractToolReferencedPath(tc: AssembledToolCall): string | null {
  if (tc.file_path !== null && tc.file_path.trim().length > 0) {
    return tc.file_path.trim();
  }
  if (tc.result !== null && tc.result.file_path !== null && tc.result.file_path.trim().length > 0) {
    return tc.result.file_path.trim();
  }
  const parsed = parseJsonSafe(tc.input_json);
  const obj = asJsonObject(parsed);
  if (obj !== null) {
    const pathKeys = ['file_path', 'path', 'TargetFile', 'AbsolutePath'];
    for (let i = 0; i < pathKeys.length; i += 1) {
      const val = getJsonString(obj, pathKeys[i]);
      if (val !== null && val.trim().length > 0) {
        return val.trim();
      }
    }
  }
  const patchText = extractPatchText(parsed, obj, tc.input_json);
  if (patchText !== null) {
    return extractPathFromPatch(patchText);
  }
  return null;
}

function getToolArgPreview(tc: AssembledToolCall): string {
  const parsed = parseJsonSafe(tc.input_json);
  if (typeof parsed === 'string') {
    return collapsePreview(parsed, 80);
  }
  const obj = asJsonObject(parsed);
  if (obj !== null) {
    const priorityKeys = [
      'file_path',
      'command',
      'path',
      'skill',
      'query',
      'description',
      'pattern',
      'url',
      'name',
      'title',
    ];
    for (let i = 0; i < priorityKeys.length; i += 1) {
      const val = getJsonString(obj, priorityKeys[i]);
      if (val !== null && val.trim().length > 0) {
        return collapsePreview(val, 80);
      }
    }
    const keys = Object.keys(obj);
    for (let i = 0; i < keys.length; i += 1) {
      const val = getJsonString(obj, keys[i]);
      if (val !== null && val.trim().length > 0 && val.length < 90) {
        return collapsePreview(val, 80);
      }
    }
  }
  if (tc.input_json !== null && tc.input_json.trim().length > 0) {
    return collapsePreview(tc.input_json, 80);
  }
  return '';
}

function formatWorkflowSection(wf: AssembledWorkflow): string {
  const lines: string[] = [];
  const title = wf.workflow_name !== null && wf.workflow_name.length > 0 ? wf.workflow_name : wf.run_id;
  lines.push(`Workflow: ${title} (${wf.run_id})`);
  const metaParts: string[] = [];
  if (wf.status !== null && wf.status.length > 0) {
    metaParts.push(`status=${wf.status}`);
  }
  metaParts.push(`agents=${wf.agent_count}`);
  const dur = formatDurationMs(wf.duration_ms);
  if (dur !== null) {
    metaParts.push(`duration=${dur}`);
  }
  if (wf.total_tokens !== null) {
    metaParts.push(`tokens=${wf.total_tokens}`);
  }
  lines.push(`Summary: ${metaParts.join(' · ')}`);
  if (wf.agents.length > 0) {
    lines.push('Workflow Agents:');
    for (let i = 0; i < wf.agents.length; i += 1) {
      const ag = wf.agents[i];
      const label = ag.label !== null && ag.label.length > 0 ? ag.label : ag.agent_id;
      const parts: string[] = [label];
      if (ag.phase !== null && ag.phase.length > 0) {
        parts.push(`phase=${ag.phase}`);
      }
      if (ag.state !== null && ag.state.length > 0) {
        parts.push(`state=${ag.state}`);
      }
      const agDur = formatDurationMs(ag.duration_ms);
      if (agDur !== null) {
        parts.push(agDur);
      }
      if (ag.tokens !== null) {
        parts.push(`${ag.tokens} tok`);
      }
      lines.push(`  - ${parts.join(' · ')}`);
    }
  }
  return lines.join('\n');
}

function formatSingleToolCallDetail(tc: AssembledToolCall): string {
  const isErr = tc.result !== null && tc.result.is_error !== 0;
  const toolLabel = tc.name.length > 0 ? tc.name : 'tool';
  const skillTag = tc.presentation === 'skill' ? ' [skill]' : '';
  const errTag = isErr ? ' [ERROR]' : '';
  const sections: string[] = [`## Tool: ${toolLabel}${skillTag}${errTag}`];

  if (tc.subagent !== null) {
    const saParts: string[] = [tc.subagent.agent_id];
    if (tc.subagent.agent_type !== null && tc.subagent.agent_type.length > 0) {
      saParts.push(`type=${tc.subagent.agent_type}`);
    }
    const saDur = formatDurationMs(tc.subagent.duration_ms);
    if (saDur !== null) {
      saParts.push(saDur);
    }
    if (tc.subagent.total_tokens !== null) {
      saParts.push(`${tc.subagent.total_tokens} tok`);
    }
    sections.push(`Subagent: ${saParts.join(' · ')}`);
    if (tc.subagent.description !== null && tc.subagent.description.trim().length > 0) {
      sections.push(`Description: ${tc.subagent.description.trim()}`);
    }
  }

  if (tc.workflow !== null) {
    sections.push(formatWorkflowSection(tc.workflow));
  }

  const parsed = parseJsonSafe(tc.input_json);
  const obj = asJsonObject(parsed);
  const oldStr = getJsonString(obj, 'old_string');
  const newStr = getJsonString(obj, 'new_string');
  const patchText = extractPatchText(parsed, obj, tc.input_json);
  const commandStr = getJsonString(obj, 'command');
  const writeContent = getJsonString(obj, 'content');
  const refPath = extractToolReferencedPath(tc);

  if (oldStr !== null && newStr !== null) {
    if (refPath !== null) {
      sections.push(`File: ${refPath}`);
    }
    sections.push(formatEditUnifiedDiff(oldStr, newStr, refPath));
  } else if (patchText !== null) {
    if (refPath !== null) {
      sections.push(`File: ${refPath}`);
    }
    sections.push(patchText);
  } else if (commandStr !== null) {
    const desc = getJsonString(obj, 'description');
    if (desc !== null && desc.trim().length > 0) {
      sections.push(`Description: ${desc.trim()}`);
    }
    const cmdLines = commandStr.split('\n');
    const formattedCmd: string[] = [];
    for (let i = 0; i < cmdLines.length; i += 1) {
      formattedCmd.push(i === 0 ? `$ ${cmdLines[i]}` : `  ${cmdLines[i]}`);
    }
    sections.push(formattedCmd.join('\n'));
  } else if (writeContent !== null && refPath !== null) {
    sections.push(`File: ${refPath}`);
    sections.push(`\`\`\`\n${writeContent}\n\`\`\``);
  } else if (typeof parsed === 'string' && parsed.trim().length > 0) {
    sections.push(`\`\`\`\n${parsed}\n\`\`\``);
  } else if (obj !== null && Object.keys(obj).length > 0) {
    if (refPath !== null) {
      sections.push(`File: ${refPath}`);
    }
    sections.push(`\`\`\`json\n${JSON.stringify(obj, null, 2)}\n\`\`\``);
  } else if (tc.input_json !== null && tc.input_json.trim().length > 0) {
    sections.push(`\`\`\`\n${tc.input_json}\n\`\`\``);
  }

  if (tc.result !== null) {
    const outHeader = tc.result.is_error !== 0 ? '### Output [ERROR]' : '### Output';
    const outContent = tc.result.content !== null ? tc.result.content : '';
    if (outContent.trim().length > 0) {
      sections.push(`${outHeader}\n\`\`\`\n${outContent}\n\`\`\``);
    } else if (tc.result.is_error !== 0) {
      sections.push(`${outHeader}\n(Tool reported error with empty output)`);
    }
  }

  return sections.join('\n\n');
}

function formatSummaryTimelineRow(summary: AssembledSummary, index: number): FormattedTimelineRow {
  const shortTs = formatShortTimestamp(summary.timestamp);
  const metaParts: string[] = [];
  if (shortTs !== null) {
    metaParts.push(shortTs);
  }
  if (summary.input_tokens !== null || summary.output_tokens !== null) {
    const totalTok = (summary.input_tokens ?? 0) + (summary.output_tokens ?? 0);
    metaParts.push(`${totalTok} tok`);
  }
  const body = summary.content !== null && summary.content.trim().length > 0
    ? summary.content.trim()
    : '(Empty summary)';
  const detailLines: string[] = [
    '# SUMMARY',
    `Summary ID: ${summary.id}`,
  ];
  if (summary.timestamp !== null) {
    detailLines.push(`Timestamp: ${summary.timestamp}`);
  }
  if (summary.input_tokens !== null || summary.output_tokens !== null) {
    detailLines.push(
      `Tokens: in ${summary.input_tokens ?? 0} / out ${summary.output_tokens ?? 0}`,
    );
  }
  detailLines.push('');
  detailLines.push(body);

  return {
    uuid: summary.id.length > 0 ? `summary:${summary.id}` : `summary:${index}`,
    badge: 'SUMMARY',
    meta: metaParts.join(' · '),
    preview: collapsePreview(body),
    isError: false,
    detailText: detailLines.join('\n'),
    referencedPath: null,
    cwd: null,
    subagentId: null,
  };
}

function classifyMessageBadge(msg: AssembledMessage): string {
  if (msg.is_meta !== 0) {
    return 'META';
  }
  if (msg.type !== 'user') {
    for (let i = 0; i < msg.tool_calls.length; i += 1) {
      if (msg.tool_calls[i].workflow !== null) {
        return 'WORKFLOW';
      }
    }
  }
  if (
    msg.type === 'assistant'
    && msg.tool_calls.length === 1
    && msg.tool_calls[0].presentation === 'skill'
    && (msg.text === null || msg.text.trim().length === 0)
  ) {
    return 'SKILL';
  }
  if (msg.type === 'assistant' && msg.content_type === 'thinking') {
    return 'THINKING';
  }
  if (msg.type === 'user') {
    return 'USER';
  }
  if (msg.type === 'assistant') {
    return 'ASSISTANT';
  }
  return msg.type.length > 0 ? msg.type.toUpperCase() : 'MESSAGE';
}

function formatMessageTimelineRow(msg: AssembledMessage): FormattedTimelineRow {
  const badge = classifyMessageBadge(msg);

  let isError = false;
  let referencedPath: string | null = null;
  let subagentId: string | null = null;
  const toolSummaries: string[] = [];

  for (let i = 0; i < msg.tool_calls.length; i += 1) {
    const tc = msg.tool_calls[i];
    if (tc.result !== null && tc.result.is_error !== 0) {
      isError = true;
    }
    if (referencedPath === null) {
      referencedPath = extractToolReferencedPath(tc);
    }
    if (subagentId === null && tc.subagent !== null && tc.subagent.agent_id.length > 0) {
      subagentId = tc.subagent.agent_id;
    }
    const argPreview = getToolArgPreview(tc);
    const name = tc.name.length > 0 ? tc.name : 'tool';
    toolSummaries.push(argPreview.length > 0 ? `${name}(${argPreview})` : name);
  }

  const metaParts: string[] = [];
  const shortTs = formatShortTimestamp(msg.timestamp);
  if (shortTs !== null) {
    metaParts.push(shortTs);
  }
  if (msg.model !== null && msg.model.length > 0) {
    metaParts.push(msg.model);
  }
  if (msg.tool_calls.length > 0) {
    if (msg.tool_calls.length === 1) {
      const onlyName = msg.tool_calls[0].name;
      metaParts.push(onlyName.length > 0 ? onlyName : '1 tool');
    } else {
      metaParts.push(`${msg.tool_calls.length} tools`);
    }
  }
  if (msg.input_tokens !== null || msg.output_tokens !== null) {
    const totalTok = (msg.input_tokens ?? 0) + (msg.output_tokens ?? 0);
    metaParts.push(`${totalTok} tok`);
  }
  const dur = formatDurationMs(msg.turn_duration_ms);
  if (dur !== null) {
    metaParts.push(dur);
  }
  if (msg.harness_kind !== null && msg.harness_kind.length > 0) {
    metaParts.push(msg.harness_kind);
  }
  if (isError) {
    metaParts.push('[ERROR]');
  }

  let basePreview: string;
  if (msg.text !== null && msg.text.trim().length > 0) {
    basePreview = collapsePreview(msg.text);
  } else if (toolSummaries.length > 0) {
    basePreview = collapsePreview(toolSummaries.join(', '));
  } else if (msg._skillMd !== null && msg._skillMd.trim().length > 0) {
    basePreview = collapsePreview(`Skill: ${msg._skillMd}`);
  } else if (msg._thinking !== null && msg._thinking.trim().length > 0) {
    basePreview = collapsePreview(`Thinking: ${msg._thinking}`);
  } else {
    basePreview = `(${msg.content_type !== null && msg.content_type.length > 0 ? msg.content_type : 'empty'})`;
  }
  const preview = isError ? `[ERROR] ${basePreview}` : basePreview;

  const detailSections: string[] = [];
  const headerLines: string[] = [`# ${badge}${isError ? ' [ERROR]' : ''}`, `UUID: ${msg.uuid}`];
  if (msg.timestamp !== null) {
    headerLines.push(`Timestamp: ${msg.timestamp}`);
  }
  if (msg.model !== null && msg.model.length > 0) {
    headerLines.push(`Model: ${msg.model}`);
  }
  if (msg.cwd !== null && msg.cwd.length > 0) {
    headerLines.push(`CWD: ${msg.cwd}`);
  }
  if (msg.input_tokens !== null || msg.output_tokens !== null) {
    headerLines.push(
      `Tokens: in ${msg.input_tokens ?? 0} / out ${msg.output_tokens ?? 0}`,
    );
  }
  if (dur !== null) {
    headerLines.push(`Turn Duration: ${dur}`);
  }
  if (msg.skill !== null && msg.skill.length > 0) {
    headerLines.push(`Skill: ${msg.skill}`);
  }
  if (msg.harness_kind !== null && msg.harness_kind.length > 0) {
    headerLines.push(`Harness Kind: ${msg.harness_kind}`);
  }
  if (referencedPath !== null) {
    headerLines.push(`Referenced Path: ${referencedPath}`);
  }
  if (subagentId !== null) {
    headerLines.push(`Subagent ID: ${subagentId}`);
  }
  detailSections.push(headerLines.join('\n'));

  if (
    msg._thinking !== null
    && msg._thinking.trim().length > 0
    && msg.content_type !== 'thinking'
  ) {
    detailSections.push(`## Thinking\n\n${msg._thinking}`);
  }

  if (msg.text !== null && msg.text.length > 0) {
    if (msg.content_type === 'thinking') {
      detailSections.push(`## Thinking\n\n${msg.text}`);
    } else {
      detailSections.push(msg.text);
    }
  }

  if (msg._skillMd !== null && msg._skillMd.trim().length > 0) {
    detailSections.push(`## Skill Instructions\n\n${msg._skillMd}`);
  }

  for (let i = 0; i < msg.tool_calls.length; i += 1) {
    detailSections.push(formatSingleToolCallDetail(msg.tool_calls[i]));
  }

  return {
    uuid: msg.uuid,
    badge,
    meta: metaParts.join(' · '),
    preview,
    isError,
    detailText: detailSections.join('\n\n'),
    referencedPath,
    cwd: msg.cwd,
    subagentId,
  };
}

/**
 * Formats an ADR-0007 AssembledSessionDetail into virtualized timeline rows.
 * Zero provider branching (`source` is never inspected).
 */
export function formatSessionTimeline(detail: AssembledSessionDetail): FormattedTimelineRow[] {
  const rows: FormattedTimelineRow[] = [];
  for (let i = 0; i < detail.summaries.length; i += 1) {
    rows.push(formatSummaryTimelineRow(detail.summaries[i], i));
  }
  for (let i = 0; i < detail.messages.length; i += 1) {
    rows.push(formatMessageTimelineRow(detail.messages[i]));
  }
  return rows;
}

export function formatMemoryDetailText(mem: SyncReadyMemoryRecord): string {
  const title =
    mem.summary !== null && mem.summary.trim().length > 0 ? mem.summary.trim() : mem.id;
  const statusText =
    mem.deleted_at !== null
      ? `Archived (deleted_at=${mem.deleted_at}${mem.deleted_reason !== null && mem.deleted_reason.length > 0 ? `, reason=${mem.deleted_reason}` : ''})`
      : 'Active';

  const lines: string[] = [
    `# ${title}`,
    '',
    `ID: ${mem.id}`,
    `Status: ${statusText}`,
    `Updated At: ${mem.updated_at !== null ? mem.updated_at : '(unknown)'}`,
    `Created At: ${mem.created_at !== null ? mem.created_at : '(unknown)'}`,
  ];

  if (mem.deleted_at !== null) {
    lines.push(`Deleted At: ${mem.deleted_at}`);
  }
  lines.push(`Project: ${mem.project !== null ? mem.project : '(none)'}`);

  if (mem.session_id !== null && mem.session_id.length > 0) {
    const sessionSuffix =
      mem.session_title !== null && mem.session_title.length > 0
        ? ` (${mem.session_title})`
        : '';
    lines.push(`Session: ${mem.session_id}${sessionSuffix}`);
  } else {
    lines.push('Session: (none)');
  }

  if (mem.message_start !== null || mem.message_end !== null) {
    lines.push(
      `Messages: ${mem.message_start !== null ? mem.message_start : '?'} .. ${mem.message_end !== null ? mem.message_end : '?'}`,
    );
  }

  lines.push(`Path: ${mem.path !== null ? mem.path : '(inline / no local path)'}`);
  lines.push(`Body Source: ${mem.body_source}`);
  lines.push(`Anchors: ${mem.anchors.length > 0 ? mem.anchors.join(', ') : '(none)'}`);
  lines.push(`Summary: ${mem.summary !== null ? mem.summary : '(none)'}`);
  lines.push('');
  lines.push('## Body');
  lines.push('');
  if (mem.body !== null) {
    lines.push(mem.body);
  } else {
    lines.push('(Memory body unavailable: local markdown file is missing and no inline body is stored.)');
  }

  return lines.join('\n');
}

export function formatSettingsDetailText(
  snap: SettingsSnapshot,
  buildStatusText?: string,
): string {
  const lines: string[] = [
    '# Obelisk Native Viewer Settings',
    '',
    '## Storage Layout',
    `Layout: ${snap.paths.layout}`,
    `Home Dir: ${snap.paths.homeDir}`,
    `Config Dir: ${snap.paths.configDir}`,
    `Data Dir: ${snap.paths.dataDir}`,
    `Settings Path: ${snap.paths.settingsPath}`,
    `Auto Refresh (FSEvents): ${snap.autoRefresh ? 'enabled' : 'disabled'}`,
    `Editor Scheme: ${snap.editorScheme}`,
    '',
    '## Database & WAL',
    `Database Path: ${snap.paths.dbPath}`,
    `Database Status: ${snap.dbExists ? `present (${formatBytes(snap.dbSizeBytes)})` : 'missing (run obelisk --build to create)'}`,
    `WAL Status: ${snap.walExists ? `present (${formatBytes(snap.walSizeBytes)})` : 'not present'}`,
    '',
    '## Read-Only SQLite Pragmas',
  ];

  if (snap.pragmas !== null) {
    lines.push(`query_only: ${snap.pragmas.query_only}`);
    lines.push(`busy_timeout: ${snap.pragmas.busy_timeout} ms`);
    lines.push(`cache_size: ${snap.pragmas.cache_size}`);
    lines.push(`mmap_size: ${snap.pragmas.mmap_size} (${formatBytes(snap.pragmas.mmap_size)})`);
  } else {
    lines.push('(Database connection not open)');
  }

  lines.push('');
  lines.push('## Spotlight Guard (.metadata_never_index)');
  lines.push(`Marker Path: ${snap.paths.spotlightMarkerPath}`);
  lines.push(
    `Status: ${snap.spotlightExcluded ? 'present (Spotlight excluded)' : 'missing'}`,
  );

  lines.push('');
  lines.push(`## Configured Provider Roots (${snap.configuredRootsCount})`);
  if (snap.providerRootsSummary.length === 0) {
    lines.push('(Default provider discovery roots)');
  } else {
    for (let i = 0; i < snap.providerRootsSummary.length; i += 1) {
      const entry = snap.providerRootsSummary[i];
      lines.push(`  - ${entry.provider}: ${entry.paths.join(', ')}`);
    }
  }

  lines.push('');
  lines.push('## Index Builder (obelisk --build)');
  if (typeof buildStatusText === 'string' && buildStatusText.trim().length > 0) {
    lines.push(buildStatusText.trim());
  } else {
    lines.push('Idle');
  }

  return lines.join('\n');
}
