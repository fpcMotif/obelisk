// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{HashMap, HashSet};

use crate::types::{
    AssembledMessage, AssembledSessionDetail, AssembledToolCall, AssembledToolResult,
    CanonicalVisibility, RawMessageRow, SessionDetailInput, SubagentRow, SummaryRow,
    ToolPresentation, WorkflowAgentRow, WorkflowRow,
};

fn merge_workflow_agent(existing: &mut WorkflowAgentRow, incoming: WorkflowAgentRow) {
    if !incoming.run_id.is_empty() {
        existing.run_id = incoming.run_id;
    }
    if !incoming.session_id.is_empty() {
        existing.session_id = incoming.session_id;
    }
    if incoming.agent_type.is_some() {
        existing.agent_type = incoming.agent_type;
    }
    if incoming.description.is_some() {
        existing.description = incoming.description;
    }
    if incoming.phase.is_some() {
        existing.phase = incoming.phase;
    }
    if incoming.label.is_some() {
        existing.label = incoming.label;
    }
    if incoming.model.is_some() {
        existing.model = incoming.model;
    }
    if incoming.state.is_some() {
        existing.state = incoming.state;
    }
    if incoming.duration_ms.is_some() {
        existing.duration_ms = incoming.duration_ms;
    }
    if incoming.tokens.is_some() {
        existing.tokens = incoming.tokens;
    }
    if incoming.tool_calls.is_some() {
        existing.tool_calls = incoming.tool_calls;
    }
}

fn assemble_workflows(
    workflows: Vec<WorkflowRow>,
    extra_agents: Vec<WorkflowAgentRow>,
) -> Vec<WorkflowRow> {
    let mut agent_order: Vec<String> = Vec::new();
    let mut agents_by_id: HashMap<String, WorkflowAgentRow> = HashMap::new();

    for wf in &workflows {
        for agent in &wf.agents {
            let mut normalized = agent.clone();
            if normalized.run_id.is_empty() {
                normalized.run_id = wf.run_id.clone();
            }
            if normalized.session_id.is_empty() {
                normalized.session_id = wf.session_id.clone();
            }
            if let Some(existing) = agents_by_id.get_mut(&normalized.agent_id) {
                merge_workflow_agent(existing, normalized);
            } else {
                agent_order.push(normalized.agent_id.clone());
                agents_by_id.insert(normalized.agent_id.clone(), normalized);
            }
        }
    }

    for agent in extra_agents {
        if let Some(existing) = agents_by_id.get_mut(&agent.agent_id) {
            merge_workflow_agent(existing, agent);
        } else {
            agent_order.push(agent.agent_id.clone());
            agents_by_id.insert(agent.agent_id.clone(), agent);
        }
    }

    workflows
        .into_iter()
        .map(|mut wf| {
            let agents: Vec<WorkflowAgentRow> = agent_order
                .iter()
                .filter_map(|id| agents_by_id.get(id))
                .filter(|agent| agent.run_id == wf.run_id)
                .cloned()
                .collect();
            if wf.agent_count == 0 && !agents.is_empty() {
                wf.agent_count = agents.len();
            }
            wf.agents = agents;
            wf
        })
        .collect()
}

fn effective_message_type(row: &RawMessageRow) -> String {
    row.message_type
        .as_deref()
        .filter(|s| !s.is_empty())
        .or_else(|| row.role.as_deref().filter(|s| !s.is_empty()))
        .unwrap_or("")
        .to_string()
}

/// Provider-agnostic ADR-0007 canonical transcript session detail assembler.
pub fn assemble_session_detail(input: SessionDetailInput) -> AssembledSessionDetail {
    let session = input.session;
    let session_id_ref = session.as_ref().map(|s| s.id.as_str());

    let summaries: Vec<SummaryRow> = input
        .summaries
        .into_iter()
        .filter(|s| {
            CanonicalVisibility::from_db(s.visibility.as_deref()) == CanonicalVisibility::Visible
        })
        .map(|mut s| {
            s.visibility = Some("visible".to_string());
            s
        })
        .collect();

    let workflows = assemble_workflows(input.workflows, input.workflow_agents);

    let mut detail_messages: Vec<RawMessageRow> = input
        .messages
        .into_iter()
        .filter(|m| {
            CanonicalVisibility::from_db(m.visibility.as_deref()) == CanonicalVisibility::Visible
        })
        .filter(|m| {
            let Some(sid) = session_id_ref else {
                return true;
            };
            match m.agent_id.as_deref() {
                None | Some("") => true,
                Some(aid) => aid == sid || (!m.session_id.is_empty() && aid == m.session_id),
            }
        })
        .collect();

    detail_messages.sort_by(|left, right| {
        let lt = left.timestamp.as_deref().unwrap_or("");
        let rt = right.timestamp.as_deref().unwrap_or("");
        lt.cmp(rt).then_with(|| left.uuid.cmp(&right.uuid))
    });

    let visible_message_uuids: HashSet<String> =
        detail_messages.iter().map(|m| m.uuid.clone()).collect();

    let visible_tool_calls: Vec<_> = input
        .tool_calls
        .into_iter()
        .filter(|tc| visible_message_uuids.contains(&tc.message_uuid))
        .collect();

    let visible_tool_results: Vec<_> = input
        .tool_results
        .into_iter()
        .filter(|tr| visible_message_uuids.contains(&tr.message_uuid))
        .collect();

    let visible_call_ids: HashSet<String> =
        visible_tool_calls.iter().map(|tc| tc.id.clone()).collect();

    let attached_result_message_uuids: HashSet<String> = visible_tool_results
        .iter()
        .filter(|tr| visible_call_ids.contains(&tr.tool_use_id))
        .map(|tr| tr.message_uuid.clone())
        .collect();

    let mut results_by_call_id: HashMap<String, AssembledToolResult> = HashMap::new();
    for tr in visible_tool_results {
        results_by_call_id.insert(
            tr.tool_use_id.clone(),
            AssembledToolResult {
                tool_use_id: tr.tool_use_id,
                message_uuid: tr.message_uuid,
                content: tr.content,
                content_total_bytes: tr.content_total_bytes,
                is_truncated_preview: tr.is_truncated_preview,
                file_path: tr.file_path,
                is_error: tr.is_error,
            },
        );
    }

    let mut subagents_by_call_id: HashMap<String, SubagentRow> = HashMap::new();
    for sa in &input.subagents {
        if let Some(parent_id) = sa.parent_tool_use_id.as_deref().filter(|s| !s.is_empty()) {
            subagents_by_call_id.insert(parent_id.to_string(), sa.clone());
        }
    }

    let mut workflows_by_call_id: HashMap<String, WorkflowRow> = HashMap::new();
    for wf in &workflows {
        if let Some(parent_id) = wf.parent_tool_use_id.as_deref().filter(|s| !s.is_empty()) {
            workflows_by_call_id.insert(parent_id.to_string(), wf.clone());
        }
    }

    let mut calls_by_message_uuid: HashMap<String, Vec<AssembledToolCall>> = HashMap::new();
    for tc in visible_tool_calls {
        let assembled_call = AssembledToolCall {
            result: results_by_call_id.get(&tc.id).cloned(),
            subagent: subagents_by_call_id.get(&tc.id).cloned(),
            workflow: workflows_by_call_id.get(&tc.id).cloned(),
            id: tc.id,
            message_uuid: tc.message_uuid.clone(),
            name: tc.name.unwrap_or_default(),
            presentation: ToolPresentation::from_db(tc.presentation.as_deref()),
            input_json: tc.input_json,
            input_total_bytes: tc.input_total_bytes,
            is_truncated_preview: tc.is_truncated_preview,
            file_path: tc.file_path,
        };
        calls_by_message_uuid
            .entry(tc.message_uuid)
            .or_default()
            .push(assembled_call);
    }

    let mut raw: Vec<AssembledMessage> = detail_messages
        .into_iter()
        .map(|m| {
            let effective_type = effective_message_type(&m);
            let tool_calls = calls_by_message_uuid.remove(&m.uuid).unwrap_or_default();
            AssembledMessage {
                uuid: m.uuid,
                session_id: m.session_id,
                effective_type,
                parent_uuid: m.parent_uuid,
                timestamp: m.timestamp,
                role: m.role,
                text: m.text,
                content_type: m.content_type,
                is_meta: m.is_meta,
                model: m.model,
                is_sidechain: m.is_sidechain,
                agent_id: m.agent_id,
                input_tokens: m.input_tokens,
                output_tokens: m.output_tokens,
                cwd: m.cwd,
                skill: m.skill,
                turn_duration_ms: m.turn_duration_ms,
                harness_kind: m.harness_kind,
                thinking: None,
                skill_md: None,
                tool_calls,
            }
        })
        .collect();

    // Pass 1: attach `:think` reasoning parts linked via `parent_uuid` onto their parent response.
    let raw_index_by_uuid: HashMap<String, usize> = raw
        .iter()
        .enumerate()
        .map(|(idx, m)| (m.uuid.clone(), idx))
        .collect();
    let mut attached_thinking: HashSet<String> = HashSet::new();
    let mut parent_thinking_updates: Vec<(usize, String, String)> = Vec::new();

    for msg in &raw {
        if msg.effective_type != "assistant" || msg.content_type.as_deref() != Some("thinking") {
            continue;
        }
        let Some(parent_uuid) = msg.parent_uuid.as_deref() else {
            continue;
        };
        let Some(&parent_idx) = raw_index_by_uuid.get(parent_uuid) else {
            continue;
        };
        let parent = &raw[parent_idx];
        let think_prefix = format!("{}:think", parent.uuid);
        if parent.effective_type != "assistant"
            || parent.content_type.as_deref() == Some("thinking")
            || !msg.uuid.starts_with(&think_prefix)
        {
            continue;
        }
        parent_thinking_updates.push((
            parent_idx,
            msg.uuid.clone(),
            msg.text.clone().unwrap_or_default(),
        ));
    }

    for (parent_idx, child_uuid, text) in parent_thinking_updates {
        let parent = &mut raw[parent_idx];
        match parent.thinking.as_mut() {
            Some(existing) if !existing.is_empty() => {
                existing.push_str("\n\n");
                existing.push_str(&text);
            }
            _ => {
                parent.thinking = Some(text);
            }
        }
        attached_thinking.insert(child_uuid);
    }

    let omit_tool_result_message = |msg: &AssembledMessage| -> bool {
        msg.content_type.as_deref() == Some("tool_result")
            && (attached_result_message_uuids.contains(&msg.uuid)
                || msg.text.as_deref().unwrap_or("").is_empty())
    };

    // Pass 2: sequential folding of consecutive thinking, tool_use runs, skill_instructions, and trailing tool_use.
    let mut output: Vec<AssembledMessage> = Vec::with_capacity(raw.len());
    let mut index = 0usize;
    while index < raw.len() {
        if attached_thinking.contains(&raw[index].uuid) || omit_tool_result_message(&raw[index]) {
            index += 1;
            continue;
        }

        if raw[index].effective_type == "assistant"
            && raw[index].content_type.as_deref() == Some("thinking")
        {
            let mut thinking_parts = vec![raw[index].text.clone().unwrap_or_default()];
            let mut next_index = index + 1;
            while next_index < raw.len() {
                if attached_thinking.contains(&raw[next_index].uuid) {
                    next_index += 1;
                    continue;
                }
                if raw[next_index].effective_type == "assistant"
                    && raw[next_index].content_type.as_deref() == Some("thinking")
                {
                    thinking_parts.push(raw[next_index].text.clone().unwrap_or_default());
                    next_index += 1;
                } else {
                    break;
                }
            }
            let joined = thinking_parts.join("\n\n");
            if next_index < raw.len()
                && raw[next_index].effective_type == "assistant"
                && raw[next_index].content_type.as_deref() != Some("thinking")
            {
                raw[next_index].thinking = Some(joined);
                index = next_index;
                continue;
            }
            let mut standalone = raw[index].clone();
            standalone.text = Some(joined);
            standalone.content_type = Some("thinking".to_string());
            output.push(standalone);
            index = next_index;
            continue;
        }

        if raw[index].effective_type == "assistant"
            && raw[index].content_type.as_deref() == Some("tool_use")
        {
            let mut merged = raw[index].clone();
            let skill_only = merged.tool_calls.len() == 1
                && merged.tool_calls[0].presentation == ToolPresentation::Skill;
            let mut next_index = index + 1;
            while next_index < raw.len() {
                if attached_thinking.contains(&raw[next_index].uuid) {
                    next_index += 1;
                    continue;
                }
                let next = &raw[next_index];
                if omit_tool_result_message(next) {
                    next_index += 1;
                    continue;
                }
                if next.content_type.as_deref() == Some("skill_instructions")
                    && next.text.as_deref().is_some_and(|t| !t.is_empty())
                {
                    merged.skill_md = next.text.clone();
                    next_index += 1;
                    continue;
                }
                if !skill_only
                    && next.effective_type == "assistant"
                    && next.content_type.as_deref() == Some("tool_use")
                {
                    merged.tool_calls.extend(next.tool_calls.iter().cloned());
                    if merged.text.as_deref().unwrap_or("").is_empty()
                        && next.text.as_deref().is_some_and(|t| !t.is_empty())
                    {
                        merged.text = next.text.clone();
                    }
                    next_index += 1;
                    continue;
                }
                break;
            }
            output.push(merged);
            index = next_index;
            continue;
        }

        let mut assembled = raw[index].clone();
        if assembled.effective_type == "assistant"
            && assembled.content_type.as_deref() != Some("tool_use")
            && assembled.content_type.as_deref() != Some("thinking")
        {
            let mut next_index = index + 1;
            while next_index < raw.len() {
                if attached_thinking.contains(&raw[next_index].uuid) {
                    next_index += 1;
                    continue;
                }
                let next = &raw[next_index];
                if omit_tool_result_message(next) {
                    next_index += 1;
                    continue;
                }
                if next.effective_type == "assistant"
                    && next.content_type.as_deref() == Some("tool_use")
                {
                    assembled.tool_calls.extend(next.tool_calls.iter().cloned());
                    next_index += 1;
                    continue;
                }
                break;
            }
            output.push(assembled);
            index = next_index;
            continue;
        }

        output.push(assembled);
        index += 1;
    }

    AssembledSessionDetail {
        session,
        messages: output,
        subagents: input.subagents,
        workflows,
        summaries,
    }
}
