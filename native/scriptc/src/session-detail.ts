// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import type {
  AssembledMessage,
  AssembledSessionDetail,
  AssembledSubagentRef,
  AssembledSummary,
  AssembledToolCall,
  AssembledToolResult,
  AssembledWorkflow,
  RawMessageRow,
  RawSubagentRow,
  RawSummaryRow,
  RawToolCallRow,
  RawToolResultRow,
  RawWorkflowAgentRow,
  RawWorkflowRow,
  SessionMetadata,
} from './types.js';

function canonicalVisibility(value: string | null | undefined): 'visible' | 'inactive' | 'hidden' {
  if (value === null || value === undefined || value === 'visible') {
    return 'visible';
  }
  if (value === 'inactive') {
    return 'inactive';
  }
  return 'hidden';
}

function mergeWorkflowAgent(
  prev: RawWorkflowAgentRow,
  next: RawWorkflowAgentRow,
): RawWorkflowAgentRow {
  return {
    agent_id: next.agent_id || prev.agent_id,
    run_id: next.run_id || prev.run_id,
    session_id: next.session_id || prev.session_id,
    agent_type: next.agent_type !== null ? next.agent_type : prev.agent_type,
    description: next.description !== null ? next.description : prev.description,
    phase: next.phase !== null ? next.phase : prev.phase,
    label: next.label !== null ? next.label : prev.label,
    model: next.model !== null ? next.model : prev.model,
    state: next.state !== null ? next.state : prev.state,
    duration_ms: next.duration_ms !== null ? next.duration_ms : prev.duration_ms,
    tokens: next.tokens !== null ? next.tokens : prev.tokens,
    tool_calls: next.tool_calls !== null ? next.tool_calls : prev.tool_calls,
  };
}

function cloneAssembledMessage(msg: AssembledMessage): AssembledMessage {
  return {
    uuid: msg.uuid,
    session_id: msg.session_id,
    type: msg.type,
    parent_uuid: msg.parent_uuid,
    timestamp: msg.timestamp,
    role: msg.role,
    text: msg.text,
    content_type: msg.content_type,
    is_meta: msg.is_meta,
    visibility: 'visible',
    model: msg.model,
    is_sidechain: msg.is_sidechain,
    agent_id: msg.agent_id,
    input_tokens: msg.input_tokens,
    output_tokens: msg.output_tokens,
    cwd: msg.cwd,
    skill: msg.skill,
    turn_duration_ms: msg.turn_duration_ms,
    source: msg.source,
    harness_kind: msg.harness_kind,
    tool_calls: [...msg.tool_calls],
    _thinking: msg._thinking,
    _skillMd: msg._skillMd,
  };
}

/**
 * Pure ADR-0007 projection from persisted canonical SQLite rows into session detail.
 * Never branches on provider `source` and never parses message text to infer semantics.
 */
export function assembleSessionDetailFromRows(input: {
  session: SessionMetadata | null;
  messages: RawMessageRow[];
  toolCalls: RawToolCallRow[];
  toolResults: RawToolResultRow[];
  subagents: RawSubagentRow[];
  workflows: RawWorkflowRow[];
  workflowAgents: RawWorkflowAgentRow[];
  summaries: RawSummaryRow[];
}): AssembledSessionDetail {
  // 1. Deduplicate workflowAgents by agent_id (non-null fields overwrite) preserving insertion order.
  const workflowAgentOrder: string[] = [];
  const workflowAgentsById = new Map<string, RawWorkflowAgentRow>();
  for (let i = 0; i < input.workflowAgents.length; i += 1) {
    const agent = input.workflowAgents[i];
    const existing = workflowAgentsById.get(agent.agent_id);
    if (existing !== undefined) {
      workflowAgentsById.set(agent.agent_id, mergeWorkflowAgent(existing, agent));
    } else {
      workflowAgentOrder.push(agent.agent_id);
      workflowAgentsById.set(agent.agent_id, {
        agent_id: agent.agent_id,
        run_id: agent.run_id,
        session_id: agent.session_id,
        agent_type: agent.agent_type,
        description: agent.description,
        phase: agent.phase,
        label: agent.label,
        model: agent.model,
        state: agent.state,
        duration_ms: agent.duration_ms,
        tokens: agent.tokens,
        tool_calls: agent.tool_calls,
      });
    }
  }

  const dedupedAgents: RawWorkflowAgentRow[] = [];
  for (let i = 0; i < workflowAgentOrder.length; i += 1) {
    const item = workflowAgentsById.get(workflowAgentOrder[i]);
    if (item !== undefined) {
      dedupedAgents.push(item);
    }
  }

  // 2. Attach agents to workflows by run_id.
  const assembledWorkflows: AssembledWorkflow[] = [];
  for (let i = 0; i < input.workflows.length; i += 1) {
    const wf = input.workflows[i];
    const agents: RawWorkflowAgentRow[] = [];
    for (let j = 0; j < dedupedAgents.length; j += 1) {
      const agent = dedupedAgents[j];
      if (agent.run_id === wf.run_id) {
        agents.push(agent);
      }
    }
    assembledWorkflows.push({
      run_id: wf.run_id,
      session_id: wf.session_id,
      parent_tool_use_id: wf.parent_tool_use_id,
      task_id: wf.task_id,
      script: wf.script,
      result_json: wf.result_json,
      timestamp: wf.timestamp,
      agent_count: wf.agent_count !== null ? wf.agent_count : agents.length,
      duration_ms: wf.duration_ms,
      total_tokens: wf.total_tokens,
      status: wf.status,
      workflow_name: wf.workflow_name,
      agents,
    });
  }

  // 3. Filter summaries to visible-only.
  const visibleSummaries: AssembledSummary[] = [];
  for (let i = 0; i < input.summaries.length; i += 1) {
    const sum = input.summaries[i];
    if (canonicalVisibility(sum.visibility) !== 'visible') {
      continue;
    }
    visibleSummaries.push({
      id: sum.id,
      session_id: sum.session_id,
      timestamp: sum.timestamp,
      source: sum.source,
      content: sum.content,
      visibility: 'visible',
      input_tokens: sum.input_tokens,
      output_tokens: sum.output_tokens,
    });
  }

  // 4. Filter visible messages and scope main thread vs subagent detail.
  const mainSessionId = input.session !== null ? input.session.id : null;
  const visibleMessages: RawMessageRow[] = [];
  for (let i = 0; i < input.messages.length; i += 1) {
    const msg = input.messages[i];
    if (canonicalVisibility(msg.visibility) !== 'visible') {
      continue;
    }
    if (mainSessionId !== null) {
      if (msg.agent_id !== null && msg.agent_id !== '' && msg.agent_id !== mainSessionId) {
        continue;
      }
    }
    visibleMessages.push(msg);
  }

  // 5. Chronological sort by (timestamp ?? '') then uuid using JS code-unit comparison.
  visibleMessages.sort((left, right) => {
    const leftTs = left.timestamp !== null ? left.timestamp : '';
    const rightTs = right.timestamp !== null ? right.timestamp : '';
    if (leftTs !== rightTs) {
      return leftTs < rightTs ? -1 : 1;
    }
    if (left.uuid !== right.uuid) {
      return left.uuid < right.uuid ? -1 : 1;
    }
    return 0;
  });

  // 6. Filter toolCalls and toolResults to visible messages and link calls/results/subagents/workflows.
  const visibleMessageUuids = new Set<string>();
  for (let i = 0; i < visibleMessages.length; i += 1) {
    visibleMessageUuids.add(visibleMessages[i].uuid);
  }

  const visibleToolCalls: RawToolCallRow[] = [];
  const visibleCallIds = new Set<string>();
  for (let i = 0; i < input.toolCalls.length; i += 1) {
    const tc = input.toolCalls[i];
    if (visibleMessageUuids.has(tc.message_uuid)) {
      visibleToolCalls.push(tc);
      visibleCallIds.add(tc.id);
    }
  }

  const visibleToolResults: RawToolResultRow[] = [];
  const attachedResultMessageUuids = new Set<string>();
  const resultsByCallId = new Map<string, AssembledToolResult>();
  for (let i = 0; i < input.toolResults.length; i += 1) {
    const tr = input.toolResults[i];
    if (!visibleMessageUuids.has(tr.message_uuid)) {
      continue;
    }
    visibleToolResults.push(tr);
    if (visibleCallIds.has(tr.tool_use_id)) {
      attachedResultMessageUuids.add(tr.message_uuid);
    }
    resultsByCallId.set(tr.tool_use_id, {
      tool_use_id: tr.tool_use_id,
      message_uuid: tr.message_uuid,
      session_id: tr.session_id,
      content: tr.content,
      file_path: tr.file_path,
      is_error: tr.is_error ? 1 : 0,
    });
  }

  const subagentsByCallId = new Map<string, AssembledSubagentRef>();
  for (let i = 0; i < input.subagents.length; i += 1) {
    const sa = input.subagents[i];
    if (sa.parent_tool_use_id !== null && sa.parent_tool_use_id.length > 0) {
      subagentsByCallId.set(sa.parent_tool_use_id, {
        agent_id: sa.agent_id,
        agent_type: sa.agent_type,
        description: sa.description,
        duration_ms: sa.duration_ms,
        total_tokens: sa.total_tokens,
      });
    }
  }

  const workflowsByCallId = new Map<string, AssembledWorkflow>();
  for (let i = 0; i < assembledWorkflows.length; i += 1) {
    const wf = assembledWorkflows[i];
    if (wf.parent_tool_use_id !== null && wf.parent_tool_use_id.length > 0) {
      workflowsByCallId.set(wf.parent_tool_use_id, wf);
    }
  }

  const callsByMessageUuid = new Map<string, AssembledToolCall[]>();
  for (let i = 0; i < visibleToolCalls.length; i += 1) {
    const tc = visibleToolCalls[i];
    const attachedResult = resultsByCallId.get(tc.id);
    const attachedSubagent = subagentsByCallId.get(tc.id);
    const attachedWorkflow = workflowsByCallId.get(tc.id);
    const assembledCall: AssembledToolCall = {
      id: tc.id,
      name: tc.name !== null ? tc.name : '',
      presentation: tc.presentation === 'skill' ? 'skill' : 'default',
      input_json: tc.input_json,
      file_path: tc.file_path,
      result: attachedResult !== undefined ? attachedResult : null,
      subagent: attachedSubagent !== undefined ? attachedSubagent : null,
      workflow: attachedWorkflow !== undefined ? attachedWorkflow : null,
    };
    const existingCalls = callsByMessageUuid.get(tc.message_uuid);
    if (existingCalls !== undefined) {
      existingCalls.push(assembledCall);
    } else {
      callsByMessageUuid.set(tc.message_uuid, [assembledCall]);
    }
  }

  const raw: AssembledMessage[] = [];
  const rawByUuid = new Map<string, AssembledMessage>();
  for (let i = 0; i < visibleMessages.length; i += 1) {
    const msg = visibleMessages[i];
    const calls = callsByMessageUuid.get(msg.uuid);
    const normalizedType =
      msg.type !== null && msg.type.length > 0
        ? msg.type
        : msg.role !== null && msg.role.length > 0
          ? msg.role
          : '';
    const assembledMsg: AssembledMessage = {
      uuid: msg.uuid,
      session_id: msg.session_id,
      type: normalizedType,
      parent_uuid: msg.parent_uuid,
      timestamp: msg.timestamp,
      role: msg.role,
      text: msg.text,
      content_type: msg.content_type,
      is_meta: msg.is_meta ? 1 : 0,
      visibility: 'visible',
      model: msg.model,
      is_sidechain: msg.is_sidechain ? 1 : 0,
      agent_id: msg.agent_id,
      input_tokens: msg.input_tokens,
      output_tokens: msg.output_tokens,
      cwd: msg.cwd,
      skill: msg.skill,
      turn_duration_ms: msg.turn_duration_ms,
      source: msg.source,
      harness_kind: msg.harness_kind,
      tool_calls: calls !== undefined ? [...calls] : [],
      _thinking: null,
      _skillMd: null,
    };
    raw.push(assembledMsg);
    rawByUuid.set(assembledMsg.uuid, assembledMsg);
  }

  const omitToolResultMessage = (message: AssembledMessage): boolean =>
    message.content_type === 'tool_result'
    && (attachedResultMessageUuids.has(message.uuid) || !message.text);

  // 7. Thinking Pass 1: attach `:think` child reasoning blocks onto their non-thinking assistant parent.
  const attachedThinking = new Set<string>();
  for (let i = 0; i < raw.length; i += 1) {
    const message = raw[i];
    if (message.type !== 'assistant' || message.content_type !== 'thinking') {
      continue;
    }
    if (message.parent_uuid === null || message.parent_uuid.length === 0) {
      continue;
    }
    const parent = rawByUuid.get(message.parent_uuid);
    if (
      parent === undefined
      || parent.type !== 'assistant'
      || parent.content_type === 'thinking'
      || !message.uuid.startsWith(`${parent.uuid}:think`)
    ) {
      continue;
    }
    const part = message.text !== null ? message.text : '';
    parent._thinking =
      parent._thinking !== null && parent._thinking.length > 0
        ? `${parent._thinking}\n\n${part}`
        : part;
    attachedThinking.add(message.uuid);
  }

  // 8. Sequential Grouping Pass 2.
  const output: AssembledMessage[] = [];
  for (let index = 0; index < raw.length; index += 1) {
    const message = raw[index];
    if (attachedThinking.has(message.uuid)) {
      continue;
    }
    if (omitToolResultMessage(message)) {
      continue;
    }

    if (message.type === 'assistant' && message.content_type === 'thinking') {
      const thinkingParts: string[] = [message.text !== null ? message.text : ''];
      let nextIndex = index + 1;
      while (nextIndex < raw.length) {
        const nextMsg = raw[nextIndex];
        if (nextMsg.type === 'assistant' && nextMsg.content_type === 'thinking') {
          thinkingParts.push(nextMsg.text !== null ? nextMsg.text : '');
          nextIndex += 1;
        } else {
          break;
        }
      }
      const joinedThinking = thinkingParts.join('\n\n');
      if (nextIndex < raw.length) {
        const target = raw[nextIndex];
        if (target.type === 'assistant' && target.content_type !== 'thinking') {
          target._thinking = joinedThinking;
          index = nextIndex - 1;
          continue;
        }
      }
      const standalone = cloneAssembledMessage(message);
      standalone.text = joinedThinking;
      standalone.content_type = 'thinking';
      output.push(standalone);
      index = nextIndex - 1;
      continue;
    }

    if (message.type === 'assistant' && message.content_type === 'tool_use') {
      const merged = cloneAssembledMessage(message);
      const skillOnly =
        merged.tool_calls.length === 1 && merged.tool_calls[0].presentation === 'skill';
      let nextIndex = index + 1;
      while (nextIndex < raw.length) {
        const next = raw[nextIndex];
        if (omitToolResultMessage(next)) {
          nextIndex += 1;
          continue;
        }
        if (
          next.content_type === 'skill_instructions'
          && next.text !== null
          && next.text.length > 0
        ) {
          merged._skillMd = next.text;
          nextIndex += 1;
          continue;
        }
        if (!skillOnly && next.type === 'assistant' && next.content_type === 'tool_use') {
          for (let c = 0; c < next.tool_calls.length; c += 1) {
            merged.tool_calls.push(next.tool_calls[c]);
          }
          if (
            next.text !== null
            && next.text.length > 0
            && (merged.text === null || merged.text.length === 0)
          ) {
            merged.text = next.text;
          }
          nextIndex += 1;
          continue;
        }
        break;
      }
      output.push(merged);
      index = nextIndex - 1;
      continue;
    }

    const assembled = cloneAssembledMessage(message);
    if (
      message.type === 'assistant'
      && message.content_type !== 'tool_use'
      && message.content_type !== 'thinking'
    ) {
      let nextIndex = index + 1;
      while (nextIndex < raw.length) {
        const next = raw[nextIndex];
        if (omitToolResultMessage(next)) {
          nextIndex += 1;
          continue;
        }
        if (next.type === 'assistant' && next.content_type === 'tool_use') {
          for (let c = 0; c < next.tool_calls.length; c += 1) {
            assembled.tool_calls.push(next.tool_calls[c]);
          }
          nextIndex += 1;
          continue;
        }
        break;
      }
      index = nextIndex - 1;
    }
    output.push(assembled);
  }

  return {
    session: input.session,
    messages: output,
    subagents: [...input.subagents],
    workflows: assembledWorkflows,
    summaries: visibleSummaries,
  };
}
