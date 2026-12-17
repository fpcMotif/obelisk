// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Canonical ADR-0007 Session Detail assembler, subagent timeline loader, and
//! pre-computed tool preview/diff extractor.
//!
//! This module contains zero provider branching and never parses message text to
//! infer `is_meta`, `visibility`, or tool relationships.

use std::collections::{HashMap, HashSet};

use rusqlite::{Connection, OptionalExtension, params};
use serde_json::Value;

use crate::types::{
    FullToolCallPayload, SessionDetailView, SessionHeaderView, SessionSummaryView, SubagentBadge,
    SubagentDetailView, TimelineMessageView, ToolCallView, ToolDiffPayload, WorkflowAgentView,
    WorkflowView,
};

const MESSAGE_TEXT_CHAR_LIMIT: usize = 8_192;
const TOOL_PREVIEW_CHAR_LIMIT: usize = 4_096;
const ARG_PREVIEW_CHAR_LIMIT: usize = 96;
const MAX_LCS_CELLS: usize = 65_536;

/// Table-shaped session metadata row before canonical session-detail assembly.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawSessionRow {
    pub id: String,
    pub title: Option<String>,
    pub project: Option<String>,
    pub project_path: Option<String>,
    pub started_at: Option<String>,
    pub ended_at: Option<String>,
    pub git_branch: Option<String>,
    pub version: Option<String>,
    pub message_count: Option<i64>,
    pub jsonl_path: Option<String>,
    pub source: Option<String>,
    pub started_by: Option<String>,
}

/// Table-shaped message row before canonical session-detail assembly.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawMessageRow {
    pub uuid: String,
    pub session_id: Option<String>,
    pub message_type: Option<String>,
    pub role: Option<String>,
    pub parent_uuid: Option<String>,
    pub timestamp: Option<String>,
    pub text: Option<String>,
    pub content_type: Option<String>,
    pub is_meta: Option<i64>,
    pub visibility: Option<String>,
    pub model: Option<String>,
    pub is_sidechain: Option<i64>,
    pub agent_id: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cwd: Option<String>,
    pub skill: Option<String>,
    pub turn_duration_ms: Option<i64>,
    pub source: Option<String>,
    pub harness_kind: Option<String>,
}

/// Table-shaped tool-call row in provider insertion order (`ORDER BY tc.rowid`).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawToolCallRow {
    pub id: String,
    pub message_uuid: String,
    pub session_id: Option<String>,
    pub name: String,
    pub presentation: Option<String>,
    pub input_json: Option<String>,
    pub file_path: Option<String>,
}

/// Table-shaped tool-result row before canonical attachment.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawToolResultRow {
    pub tool_use_id: String,
    pub message_uuid: Option<String>,
    pub session_id: Option<String>,
    pub content: Option<String>,
    pub file_path: Option<String>,
    pub is_error: Option<i64>,
}

/// Table-shaped subagent row linked to a session and optional parent tool call.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawSubagentRow {
    pub agent_id: String,
    pub session_id: Option<String>,
    pub parent_tool_use_id: Option<String>,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
}

/// Table-shaped workflow-agent row belonging to a workflow run (`run_id`).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawWorkflowAgentRow {
    pub agent_id: String,
    pub run_id: Option<String>,
    pub session_id: Option<String>,
    pub agent_type: Option<String>,
    pub description: Option<String>,
    pub phase: Option<String>,
    pub label: Option<String>,
    pub model: Option<String>,
    pub state: Option<String>,
    pub duration_ms: Option<i64>,
    pub tokens: Option<i64>,
    pub tool_calls: Option<i64>,
}

/// Table-shaped workflow row with optional embedded or separately supplied `workflow_agents`.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawWorkflowRow {
    pub run_id: String,
    pub session_id: Option<String>,
    pub parent_tool_use_id: Option<String>,
    pub workflow_name: Option<String>,
    pub status: Option<String>,
    pub duration_ms: Option<i64>,
    pub total_tokens: Option<i64>,
    pub agent_count: Option<i64>,
    pub agents: Vec<RawWorkflowAgentRow>,
}

/// Table-shaped summary row before canonical visibility filtering.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawSummaryRow {
    pub id: String,
    pub session_id: Option<String>,
    pub timestamp: Option<String>,
    pub source: Option<String>,
    pub content: Option<String>,
    pub visibility: Option<String>,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
}

/// Complete table-shaped input accepted by [`assemble_session_detail_from_rows`].
#[derive(Debug, Clone, Default, PartialEq)]
pub struct RawSessionDetailRows {
    pub session: Option<RawSessionRow>,
    pub messages: Vec<RawMessageRow>,
    pub tool_calls: Vec<RawToolCallRow>,
    pub tool_results: Vec<RawToolResultRow>,
    pub subagents: Vec<RawSubagentRow>,
    pub workflows: Vec<RawWorkflowRow>,
    pub workflow_agents: Vec<RawWorkflowAgentRow>,
    pub summaries: Vec<RawSummaryRow>,
}

/// Returns `true` only when `visibility` is `None` or `Some("visible")` per ADR 0007.
/// `"inactive"`, `"hidden"`, and any unknown future visibility states return `false`.
pub fn is_canonically_visible(visibility: Option<&str>) -> bool {
    matches!(visibility, None | Some("visible"))
}

/// Pure ADR-0007 canonical session-detail assembler over table-shaped rows.
pub fn assemble_session_detail_from_rows(input: RawSessionDetailRows) -> SessionDetailView {
    let session_id_hint = input.session.as_ref().map(|row| row.id.clone());
    let session_header = input.session.map(into_session_header_view);

    let assembled_workflows = assemble_workflows(&input.workflows, &input.workflow_agents);
    let subagent_badges: Vec<SubagentBadge> = input
        .subagents
        .iter()
        .map(into_subagent_badge)
        .collect();

    let mut detail_messages: Vec<RawMessageRow> = input
        .messages
        .into_iter()
        .filter(|msg| is_canonically_visible(msg.visibility.as_deref()))
        .filter(|msg| is_main_timeline_message(msg, session_id_hint.as_deref()))
        .collect();

    sort_messages_deterministically(&mut detail_messages);

    let assembled_messages = assemble_timeline_messages(
        detail_messages,
        &input.tool_calls,
        &input.tool_results,
        &input.subagents,
        &assembled_workflows,
    );

    let visible_summaries: Vec<SessionSummaryView> = input
        .summaries
        .into_iter()
        .filter(|summary| is_canonically_visible(summary.visibility.as_deref()))
        .map(|summary| SessionSummaryView {
            id: summary.id,
            timestamp: summary.timestamp,
            source: summary.source.filter(|s| !s.is_empty()),
            content: summary.content.unwrap_or_default(),
            input_tokens: summary.input_tokens,
            output_tokens: summary.output_tokens,
        })
        .collect();

    SessionDetailView {
        session: session_header,
        messages: assembled_messages,
        workflows: assembled_workflows,
        summaries: visible_summaries,
        subagents: subagent_badges,
    }
}

/// Queries SQLite for a session's canonical transcript rows and assembles its [`SessionDetailView`].
pub fn query_session_detail(
    conn: &Connection,
    session_id: &str,
) -> Result<SessionDetailView, String> {
    let session = query_raw_session(conn, session_id)?;
    let messages = query_raw_main_messages(conn, session_id)?;
    let tool_calls = query_raw_main_tool_calls(conn, session_id)?;
    let tool_results = query_raw_main_tool_results(conn, session_id)?;
    let subagents = query_raw_subagents(conn, session_id)?;
    let (workflows, workflow_agents) = query_raw_workflows(conn, session_id)?;
    let summaries = query_raw_summaries(conn, session_id)?;

    Ok(assemble_session_detail_from_rows(RawSessionDetailRows {
        session,
        messages,
        tool_calls,
        tool_results,
        subagents,
        workflows,
        workflow_agents,
        summaries,
    }))
}

/// Queries and assembles a subagent's canonical conversation timeline (`messages.agent_id == agent_id`).
pub fn query_subagent_detail(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<SubagentDetailView, String> {
    let metadata = query_subagent_metadata(conn, session_id, agent_id)?;
    let mut messages = query_raw_subagent_messages(conn, session_id, agent_id)?;
    let tool_calls = query_raw_subagent_tool_calls(conn, session_id, agent_id)?;
    let tool_results = query_raw_subagent_tool_results(conn, session_id, agent_id)?;
    let subagents = query_raw_subagents_for_scope(conn, session_id, agent_id)?;
    let (workflows, workflow_agents) = query_raw_workflows_for_scope(conn, session_id, agent_id)?;

    let assembled_workflows = assemble_workflows(&workflows, &workflow_agents);
    sort_messages_deterministically(&mut messages);
    let assembled_messages = assemble_timeline_messages(
        messages,
        &tool_calls,
        &tool_results,
        &subagents,
        &assembled_workflows,
    );

    let (agent_type, description, duration_ms, total_tokens) = match metadata {
        Some(meta) => (
            meta.agent_type,
            meta.description,
            meta.duration_ms,
            meta.total_tokens,
        ),
        None => (None, None, None, None),
    };

    Ok(SubagentDetailView {
        session_id: session_id.to_string(),
        agent_id: agent_id.to_string(),
        agent_type,
        description,
        duration_ms,
        total_tokens,
        messages: assembled_messages,
    })
}

/// Fetches the full untruncated text of a message by `uuid`, returning `Ok(None)` when
/// the message is absent or its canonical visibility is not `"visible"`.
pub fn query_message_full_text(conn: &Connection, uuid: &str) -> Result<Option<String>, String> {
    let row: Option<(Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT text, visibility FROM messages WHERE uuid = ?1",
            params![uuid],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()
        .map_err(|err| format!("Failed to query message full text for {uuid}: {err}"))?;

    match row {
        Some((text, visibility)) if is_canonically_visible(visibility.as_deref()) => Ok(text),
        _ => Ok(None),
    }
}

/// Fetches the full untruncated input JSON and tool result content for a visible tool call.
pub fn query_full_tool_call(
    conn: &Connection,
    session_id: &str,
    call_id: &str,
) -> Result<Option<FullToolCallPayload>, String> {
    let call_row: Option<(String, Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT tc.id, tc.input_json, m.visibility
             FROM tool_calls tc
             JOIN messages m ON m.uuid = tc.message_uuid
             WHERE tc.id = ?1
               AND (
                   ?2 = ''
                   OR tc.session_id = ?2
                   OR m.session_id = ?2
                   OR EXISTS (
                       SELECT 1 FROM subagents sa
                       WHERE sa.session_id = ?2 AND sa.agent_id = m.agent_id
                   )
               )",
            params![call_id, session_id],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .optional()
        .map_err(|err| format!("Failed to query full tool call {call_id}: {err}"))?;

    let (id, raw_input_json, message_visibility) = match call_row {
        Some(found) => found,
        None => return Ok(None),
    };

    if !is_canonically_visible(message_visibility.as_deref()) {
        return Ok(None);
    }

    let formatted_input = format_tool_input_json(raw_input_json.as_deref().unwrap_or(""));

    let mut result_stmt = conn
        .prepare(
            "SELECT tr.content, tr.is_error, rm.visibility
             FROM tool_results tr
             JOIN messages rm ON rm.uuid = tr.message_uuid
             WHERE tr.tool_use_id = ?1
             ORDER BY tr.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare full tool result query for {call_id}: {err}"))?;

    let result_rows = result_stmt
        .query_map(params![call_id], |row| {
            Ok((
                row.get::<_, Option<String>>(0)?,
                row.get::<_, Option<i64>>(1)?,
                row.get::<_, Option<String>>(2)?,
            ))
        })
        .map_err(|err| format!("Failed to execute full tool result query for {call_id}: {err}"))?;

    let mut result_content: Option<String> = None;
    let mut is_error = false;
    for item in result_rows {
        let (content, err_flag, vis) =
            item.map_err(|err| format!("Failed reading tool result row for {call_id}: {err}"))?;
        if is_canonically_visible(vis.as_deref()) {
            result_content = Some(content.unwrap_or_default());
            is_error = err_flag.unwrap_or(0) != 0;
        }
    }

    Ok(Some(FullToolCallPayload {
        id,
        input_json: formatted_input,
        result_content,
        is_error,
    }))
}

#[derive(Debug, Clone)]
struct WorkingMessage {
    uuid: String,
    message_type: String,
    parent_uuid: Option<String>,
    timestamp: Option<String>,
    full_text: Option<String>,
    content_type: Option<String>,
    is_meta: bool,
    model: Option<String>,
    cwd: Option<String>,
    skill: Option<String>,
    input_tokens: Option<i64>,
    output_tokens: Option<i64>,
    turn_duration_ms: Option<i64>,
    thinking: Option<String>,
    skill_md: Option<String>,
    tool_calls: Vec<ToolCallView>,
}

fn into_session_header_view(raw: RawSessionRow) -> SessionHeaderView {
    let title = match raw.title {
        Some(t) if !t.trim().is_empty() => t,
        _ => "(untitled)".to_string(),
    };
    SessionHeaderView {
        id: raw.id,
        title,
        project: raw.project.filter(|s| !s.is_empty()),
        project_path: raw.project_path.filter(|s| !s.is_empty()),
        started_at: raw.started_at.filter(|s| !s.is_empty()),
        ended_at: raw.ended_at.filter(|s| !s.is_empty()),
        git_branch: raw.git_branch.filter(|s| !s.is_empty()),
        version: raw.version.filter(|s| !s.is_empty()),
        message_count: raw.message_count.unwrap_or(0).max(0) as u32,
        jsonl_path: raw.jsonl_path.filter(|s| !s.is_empty()),
        source: raw.source.unwrap_or_default(),
        started_by: raw.started_by.filter(|s| !s.is_empty()),
    }
}

fn into_subagent_badge(raw: &RawSubagentRow) -> SubagentBadge {
    SubagentBadge {
        agent_id: raw.agent_id.clone(),
        agent_type: raw.agent_type.clone().filter(|s| !s.is_empty()),
        description: raw.description.clone().filter(|s| !s.is_empty()),
        duration_ms: raw.duration_ms,
        total_tokens: raw.total_tokens,
    }
}

fn is_main_timeline_message(msg: &RawMessageRow, session_id_hint: Option<&str>) -> bool {
    let effective_session_id = msg
        .session_id
        .as_deref()
        .filter(|s| !s.is_empty())
        .or(session_id_hint);
    match msg.agent_id.as_deref() {
        None => true,
        Some(agent_id) => effective_session_id == Some(agent_id),
    }
}

fn sort_messages_deterministically(messages: &mut [RawMessageRow]) {
    messages.sort_by(|left, right| {
        let left_ts = left.timestamp.as_deref().unwrap_or("");
        let right_ts = right.timestamp.as_deref().unwrap_or("");
        left_ts
            .cmp(right_ts)
            .then_with(|| left.uuid.as_str().cmp(right.uuid.as_str()))
    });
}

fn normalize_message_type(message_type: Option<&str>, role: Option<&str>) -> String {
    if let Some(kind) = message_type
        && !kind.is_empty()
    {
        return kind.to_string();
    }
    if let Some(role_name) = role
        && !role_name.is_empty()
    {
        return role_name.to_string();
    }
    String::new()
}

fn merge_workflow_agent(target: &mut RawWorkflowAgentRow, incoming: &RawWorkflowAgentRow) {
    if incoming.run_id.is_some() {
        target.run_id.clone_from(&incoming.run_id);
    }
    if incoming.session_id.is_some() {
        target.session_id.clone_from(&incoming.session_id);
    }
    if incoming.agent_type.is_some() {
        target.agent_type.clone_from(&incoming.agent_type);
    }
    if incoming.description.is_some() {
        target.description.clone_from(&incoming.description);
    }
    if incoming.phase.is_some() {
        target.phase.clone_from(&incoming.phase);
    }
    if incoming.label.is_some() {
        target.label.clone_from(&incoming.label);
    }
    if incoming.model.is_some() {
        target.model.clone_from(&incoming.model);
    }
    if incoming.state.is_some() {
        target.state.clone_from(&incoming.state);
    }
    if incoming.duration_ms.is_some() {
        target.duration_ms = incoming.duration_ms;
    }
    if incoming.tokens.is_some() {
        target.tokens = incoming.tokens;
    }
    if incoming.tool_calls.is_some() {
        target.tool_calls = incoming.tool_calls;
    }
}

fn assemble_workflows(
    workflows: &[RawWorkflowRow],
    extra_workflow_agents: &[RawWorkflowAgentRow],
) -> Vec<WorkflowView> {
    let mut agent_order: Vec<String> = Vec::new();
    let mut agents_by_id: HashMap<String, RawWorkflowAgentRow> = HashMap::new();

    for workflow in workflows {
        for agent in &workflow.agents {
            let mut normalized = agent.clone();
            if normalized.run_id.as_deref().unwrap_or("").is_empty() {
                normalized.run_id = Some(workflow.run_id.clone());
            }
            if let Some(existing) = agents_by_id.get_mut(&normalized.agent_id) {
                merge_workflow_agent(existing, &normalized);
            } else {
                agent_order.push(normalized.agent_id.clone());
                agents_by_id.insert(normalized.agent_id.clone(), normalized);
            }
        }
    }

    for agent in extra_workflow_agents {
        if let Some(existing) = agents_by_id.get_mut(&agent.agent_id) {
            merge_workflow_agent(existing, agent);
        } else {
            agent_order.push(agent.agent_id.clone());
            agents_by_id.insert(agent.agent_id.clone(), agent.clone());
        }
    }

    workflows
        .iter()
        .map(|workflow| {
            let agents: Vec<WorkflowAgentView> = agent_order
                .iter()
                .filter_map(|agent_id| agents_by_id.get(agent_id))
                .filter(|agent| agent.run_id.as_deref() == Some(workflow.run_id.as_str()))
                .map(|agent| WorkflowAgentView {
                    agent_id: agent.agent_id.clone(),
                    phase: agent.phase.clone(),
                    label: agent.label.clone(),
                    state: agent.state.clone(),
                    model: agent.model.clone(),
                    tokens: agent.tokens,
                    duration_ms: agent.duration_ms,
                    tool_calls: agent.tool_calls,
                })
                .collect();

            let agent_count = match workflow.agent_count {
                Some(count) if count > 0 => count as u32,
                Some(_) if !agents.is_empty() => agents.len() as u32,
                Some(_) => 0,
                None => agents.len() as u32,
            };

            WorkflowView {
                run_id: workflow.run_id.clone(),
                parent_tool_use_id: workflow
                    .parent_tool_use_id
                    .clone()
                    .filter(|s| !s.is_empty()),
                workflow_name: workflow.workflow_name.clone(),
                status: workflow.status.clone(),
                duration_ms: workflow.duration_ms,
                total_tokens: workflow.total_tokens,
                agent_count,
                agents,
            }
        })
        .collect()
}

fn assemble_timeline_messages(
    messages: Vec<RawMessageRow>,
    tool_calls: &[RawToolCallRow],
    tool_results: &[RawToolResultRow],
    subagents: &[RawSubagentRow],
    workflows: &[WorkflowView],
) -> Vec<TimelineMessageView> {
    let visible_message_uuids: HashSet<&str> =
        messages.iter().map(|msg| msg.uuid.as_str()).collect();

    let visible_tool_calls: Vec<&RawToolCallRow> = tool_calls
        .iter()
        .filter(|tc| visible_message_uuids.contains(tc.message_uuid.as_str()))
        .collect();

    let visible_tool_results: Vec<&RawToolResultRow> = tool_results
        .iter()
        .filter(|tr| {
            let msg_uuid = tr.message_uuid.as_deref().unwrap_or("");
            visible_message_uuids.contains(msg_uuid)
        })
        .collect();

    let visible_call_ids: HashSet<&str> =
        visible_tool_calls.iter().map(|tc| tc.id.as_str()).collect();

    let attached_result_message_uuids: HashSet<&str> = visible_tool_results
        .iter()
        .filter(|tr| visible_call_ids.contains(tr.tool_use_id.as_str()))
        .filter_map(|tr| tr.message_uuid.as_deref())
        .collect();

    let mut results_by_call_id: HashMap<&str, &RawToolResultRow> = HashMap::new();
    for result in &visible_tool_results {
        results_by_call_id.insert(result.tool_use_id.as_str(), *result);
    }

    let mut subagents_by_call_id: HashMap<&str, &RawSubagentRow> = HashMap::new();
    for subagent in subagents {
        if let Some(parent_id) = subagent.parent_tool_use_id.as_deref()
            && !parent_id.is_empty()
        {
            subagents_by_call_id.insert(parent_id, subagent);
        }
    }

    let mut workflows_by_call_id: HashMap<&str, &WorkflowView> = HashMap::new();
    for workflow in workflows {
        if let Some(parent_id) = workflow.parent_tool_use_id.as_deref()
            && !parent_id.is_empty()
        {
            workflows_by_call_id.insert(parent_id, workflow);
        }
    }

    let mut calls_by_message_uuid: HashMap<&str, Vec<ToolCallView>> = HashMap::new();
    for raw_call in visible_tool_calls {
        let attached_result = results_by_call_id.get(raw_call.id.as_str()).copied();
        let attached_subagent = subagents_by_call_id
            .get(raw_call.id.as_str())
            .map(|sa| into_subagent_badge(sa));
        let attached_workflow = workflows_by_call_id
            .get(raw_call.id.as_str())
            .map(|wf| (*wf).clone());

        let call_view = build_tool_call_view(
            raw_call,
            attached_result,
            attached_subagent,
            attached_workflow,
        );
        calls_by_message_uuid
            .entry(raw_call.message_uuid.as_str())
            .or_default()
            .push(call_view);
    }

    let mut raw: Vec<WorkingMessage> = messages
        .into_iter()
        .map(|msg| {
            let calls = calls_by_message_uuid
                .remove(msg.uuid.as_str())
                .unwrap_or_default();
            let message_type =
                normalize_message_type(msg.message_type.as_deref(), msg.role.as_deref());
            let parent_uuid = if msg.content_type.as_deref() == Some("thinking") {
                msg.parent_uuid.filter(|s| !s.is_empty())
            } else {
                None
            };
            WorkingMessage {
                uuid: msg.uuid,
                message_type,
                parent_uuid,
                timestamp: msg.timestamp,
                full_text: msg.text,
                content_type: msg.content_type,
                is_meta: msg.is_meta.unwrap_or(0) != 0,
                model: msg.model.filter(|s| !s.is_empty()),
                cwd: msg.cwd.filter(|s| !s.is_empty()),
                skill: msg.skill.filter(|s| !s.is_empty()),
                input_tokens: msg.input_tokens,
                output_tokens: msg.output_tokens,
                turn_duration_ms: msg.turn_duration_ms,
                thinking: None,
                skill_md: None,
                tool_calls: calls,
            }
        })
        .collect();

    // Pass 1: `:think` child reasoning attachment via `parent_uuid` before sequential grouping.
    let uuid_to_index: HashMap<String, usize> = raw
        .iter()
        .enumerate()
        .map(|(idx, msg)| (msg.uuid.clone(), idx))
        .collect();

    let mut pending_think_attachments: Vec<(usize, String, String)> = Vec::new();
    for msg in &raw {
        if msg.message_type != "assistant" || msg.content_type.as_deref() != Some("thinking") {
            continue;
        }
        let Some(parent_uuid) = msg.parent_uuid.as_deref() else {
            continue;
        };
        let Some(&parent_idx) = uuid_to_index.get(parent_uuid) else {
            continue;
        };
        let parent = &raw[parent_idx];
        let expected_prefix = format!("{}:think", parent.uuid);
        if parent.message_type != "assistant"
            || parent.content_type.as_deref() == Some("thinking")
            || !msg.uuid.starts_with(&expected_prefix)
        {
            continue;
        }
        pending_think_attachments.push((
            parent_idx,
            msg.uuid.clone(),
            msg.full_text.clone().unwrap_or_default(),
        ));
    }

    let mut attached_thinking: HashSet<String> = HashSet::new();
    for (parent_idx, child_uuid, child_text) in pending_think_attachments {
        let parent = &mut raw[parent_idx];
        match parent.thinking.as_mut() {
            Some(existing) if !existing.is_empty() => {
                existing.push_str("\n\n");
                existing.push_str(&child_text);
            }
            _ => {
                if !child_text.is_empty() {
                    parent.thinking = Some(child_text);
                }
            }
        }
        attached_thinking.insert(child_uuid);
    }

    let omit_tool_result_message = |msg: &WorkingMessage| -> bool {
        msg.content_type.as_deref() == Some("tool_result")
            && (attached_result_message_uuids.contains(msg.uuid.as_str())
                || msg.full_text.as_deref().unwrap_or("").is_empty())
    };

    // Pass 2: sequential thinking grouping, standalone Skill pairing, and consecutive tool_use merging.
    let mut output: Vec<TimelineMessageView> = Vec::new();
    let mut index = 0;
    while index < raw.len() {
        if attached_thinking.contains(&raw[index].uuid) || omit_tool_result_message(&raw[index]) {
            index += 1;
            continue;
        }

        if raw[index].message_type == "assistant"
            && raw[index].content_type.as_deref() == Some("thinking")
        {
            let mut thinking_parts = vec![raw[index].full_text.clone().unwrap_or_default()];
            let mut next_index = index + 1;
            while next_index < raw.len() {
                if attached_thinking.contains(&raw[next_index].uuid) {
                    next_index += 1;
                    continue;
                }
                if raw[next_index].message_type == "assistant"
                    && raw[next_index].content_type.as_deref() == Some("thinking")
                {
                    thinking_parts.push(raw[next_index].full_text.clone().unwrap_or_default());
                    next_index += 1;
                    continue;
                }
                break;
            }

            let joined_thinking = thinking_parts.join("\n\n");
            if next_index < raw.len()
                && raw[next_index].message_type == "assistant"
                && raw[next_index].content_type.as_deref() != Some("thinking")
            {
                let next_msg = &mut raw[next_index];
                next_msg.thinking = match next_msg.thinking.take() {
                    Some(existing) if !existing.is_empty() && !joined_thinking.is_empty() => {
                        Some(format!("{joined_thinking}\n\n{existing}"))
                    }
                    Some(existing) if !existing.is_empty() => Some(existing),
                    _ if !joined_thinking.is_empty() => Some(joined_thinking),
                    _ => None,
                };
                index = next_index;
                continue;
            }

            let mut standalone = raw[index].clone();
            standalone.full_text = Some(joined_thinking);
            standalone.content_type = Some("thinking".to_string());
            output.push(into_timeline_message_view(standalone));
            index = next_index;
            continue;
        }

        if raw[index].message_type == "assistant"
            && raw[index].content_type.as_deref() == Some("tool_use")
        {
            let mut merged = raw[index].clone();
            let skill_only =
                merged.tool_calls.len() == 1 && merged.tool_calls[0].presentation == "skill";
            let mut next_index = index + 1;

            while next_index < raw.len() {
                let next = &raw[next_index];
                if attached_thinking.contains(&next.uuid) || omit_tool_result_message(next) {
                    next_index += 1;
                    continue;
                }
                if next.content_type.as_deref() == Some("skill_instructions")
                    && next.full_text.as_deref().is_some_and(|text| !text.is_empty())
                {
                    merged.skill_md.clone_from(&next.full_text);
                    next_index += 1;
                    continue;
                }
                if !skill_only
                    && next.message_type == "assistant"
                    && next.content_type.as_deref() == Some("tool_use")
                {
                    merged.tool_calls.extend(next.tool_calls.iter().cloned());
                    if merged.full_text.as_deref().unwrap_or("").is_empty()
                        && next.full_text.as_deref().is_some_and(|text| !text.is_empty())
                    {
                        merged.full_text.clone_from(&next.full_text);
                    }
                    next_index += 1;
                    continue;
                }
                break;
            }

            output.push(into_timeline_message_view(merged));
            index = next_index;
            continue;
        }

        let mut assembled = raw[index].clone();
        if assembled.message_type == "assistant"
            && assembled.content_type.as_deref() != Some("tool_use")
            && assembled.content_type.as_deref() != Some("thinking")
        {
            let mut next_index = index + 1;
            while next_index < raw.len() {
                let next = &raw[next_index];
                if attached_thinking.contains(&next.uuid) || omit_tool_result_message(next) {
                    next_index += 1;
                    continue;
                }
                if next.message_type == "assistant"
                    && next.content_type.as_deref() == Some("tool_use")
                {
                    assembled.tool_calls.extend(next.tool_calls.iter().cloned());
                    next_index += 1;
                    continue;
                }
                break;
            }
            output.push(into_timeline_message_view(assembled));
            index = next_index;
            continue;
        }

        output.push(into_timeline_message_view(assembled));
        index += 1;
    }

    output
}

fn into_timeline_message_view(msg: WorkingMessage) -> TimelineMessageView {
    let (text, text_truncated) = match msg.full_text {
        Some(raw_text) if !raw_text.is_empty() => {
            let (bounded, truncated) = truncate_utf8_chars(&raw_text, MESSAGE_TEXT_CHAR_LIMIT);
            (Some(bounded), truncated)
        }
        _ => (None, false),
    };

    TimelineMessageView {
        uuid: msg.uuid,
        message_type: msg.message_type,
        timestamp: msg.timestamp,
        text,
        text_truncated,
        content_type: msg.content_type,
        is_meta: msg.is_meta,
        model: msg.model,
        cwd: msg.cwd,
        skill: msg.skill,
        input_tokens: msg.input_tokens,
        output_tokens: msg.output_tokens,
        turn_duration_ms: msg.turn_duration_ms,
        thinking: msg.thinking.filter(|s| !s.is_empty()),
        skill_md: msg.skill_md.filter(|s| !s.is_empty()),
        tool_calls: msg.tool_calls,
    }
}

/// Truncates `value` strictly on a UTF-8 `char_indices` boundary at `max_chars` Unicode scalar values.
fn truncate_utf8_chars(value: &str, max_chars: usize) -> (String, bool) {
    if max_chars == 0 {
        return (String::new(), !value.is_empty());
    }
    if value.len() <= max_chars {
        return (value.to_string(), false);
    }
    match value.char_indices().nth(max_chars) {
        Some((byte_idx, _)) => (value[..byte_idx].to_string(), true),
        None => (value.to_string(), false),
    }
}

/// Formats `arg_preview` into a single line of at most `ARG_PREVIEW_CHAR_LIMIT` (96) Unicode scalar values.
fn format_arg_preview(raw_preview: &str) -> String {
    let single_line = raw_preview.split_whitespace().collect::<Vec<_>>().join(" ");
    if single_line.is_empty() {
        return String::new();
    }
    if single_line.len() <= ARG_PREVIEW_CHAR_LIMIT {
        return single_line;
    }
    match single_line.char_indices().nth(ARG_PREVIEW_CHAR_LIMIT) {
        Some(_) => {
            let (prefix, _) = truncate_utf8_chars(&single_line, ARG_PREVIEW_CHAR_LIMIT - 1);
            format!("{prefix}…")
        }
        None => single_line,
    }
}

fn format_tool_input_json(raw_input: &str) -> String {
    let trimmed = raw_input.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    match serde_json::from_str::<Value>(trimmed) {
        Ok(parsed) => serde_json::to_string_pretty(&parsed).unwrap_or_else(|_| raw_input.to_string()),
        Err(_) => raw_input.to_string(),
    }
}

fn build_tool_call_view(
    raw_call: &RawToolCallRow,
    attached_result: Option<&RawToolResultRow>,
    subagent: Option<SubagentBadge>,
    workflow: Option<WorkflowView>,
) -> ToolCallView {
    let presentation = if raw_call.presentation.as_deref() == Some("skill") {
        "skill".to_string()
    } else {
        "default".to_string()
    };

    let raw_input = raw_call.input_json.as_deref().unwrap_or("");
    let parsed_value = serde_json::from_str::<Value>(raw_input).ok();
    let effective_object: Option<serde_json::Map<String, Value>> = match &parsed_value {
        Some(Value::Object(map)) => Some(map.clone()),
        Some(Value::String(inner)) if inner.trim_start().starts_with('{') => {
            match serde_json::from_str::<Value>(inner) {
                Ok(Value::Object(map)) => Some(map),
                _ => None,
            }
        }
        _ => None,
    };

    let explicit_file_path = raw_call
        .file_path
        .clone()
        .filter(|s| !s.is_empty())
        .or_else(|| {
            effective_object
                .as_ref()
                .and_then(extract_file_path_from_object)
        });

    let command = effective_object
        .as_ref()
        .and_then(extract_command_from_object);

    let diff = extract_tool_diff(
        raw_input,
        parsed_value.as_ref(),
        effective_object.as_ref(),
        explicit_file_path.as_deref(),
    );

    let file_path = explicit_file_path
        .or_else(|| diff.as_ref().and_then(|d| d.file_path.clone()));

    let arg_preview = build_arg_preview(
        raw_input,
        parsed_value.as_ref(),
        effective_object.as_ref(),
        file_path.as_deref(),
        command.as_deref(),
    );

    let formatted_input = format_tool_input_json(raw_input);
    let (input_preview, input_truncated) =
        truncate_utf8_chars(&formatted_input, TOOL_PREVIEW_CHAR_LIMIT);

    let (result_preview, result_truncated, has_result, is_error) = match attached_result {
        Some(result) => {
            let content = result.content.as_deref().unwrap_or("");
            let (bounded, truncated) = truncate_utf8_chars(content, TOOL_PREVIEW_CHAR_LIMIT);
            (
                Some(bounded),
                truncated,
                true,
                result.is_error.unwrap_or(0) != 0,
            )
        }
        None => (None, false, false, false),
    };

    ToolCallView {
        id: raw_call.id.clone(),
        name: raw_call.name.clone(),
        presentation,
        arg_preview,
        input_preview,
        input_truncated,
        file_path,
        command,
        result_preview,
        result_truncated,
        has_result,
        is_error,
        diff,
        subagent,
        workflow,
    }
}

fn non_empty_str_field<'a>(
    map: &'a serde_json::Map<String, Value>,
    keys: &[&str],
) -> Option<&'a str> {
    for key in keys {
        if let Some(Value::String(val)) = map.get(*key)
            && !val.trim().is_empty()
        {
            return Some(val.as_str());
        }
    }
    None
}

fn extract_file_path_from_object(map: &serde_json::Map<String, Value>) -> Option<String> {
    non_empty_str_field(
        map,
        &[
            "file_path",
            "filePath",
            "target_file",
            "targetFile",
            "path",
            "notebook_path",
        ],
    )
    .map(ToString::to_string)
}

fn extract_command_from_object(map: &serde_json::Map<String, Value>) -> Option<String> {
    if let Some(cmd) = non_empty_str_field(map, &["command", "cmd"]) {
        return Some(cmd.to_string());
    }
    if let Some(Value::Array(items)) = map.get("cmd").or_else(|| map.get("command")) {
        let parts: Vec<&str> = items.iter().filter_map(Value::as_str).collect();
        if !parts.is_empty() {
            if parts.len() == 3
                && matches!(
                    parts[0],
                    "bash" | "/bin/bash" | "sh" | "/bin/sh" | "zsh" | "/bin/zsh"
                )
                && matches!(parts[1], "-c" | "-lc")
            {
                return Some(parts[2].to_string());
            }
            return Some(parts.join(" "));
        }
    }
    non_empty_str_field(map, &["script"]).map(ToString::to_string)
}

fn build_arg_preview(
    raw_input: &str,
    parsed_value: Option<&Value>,
    object: Option<&serde_json::Map<String, Value>>,
    file_path: Option<&str>,
    command: Option<&str>,
) -> String {
    if let Some(fp) = file_path
        && !fp.trim().is_empty()
    {
        return format_arg_preview(fp);
    }
    if let Some(cmd) = command
        && !cmd.trim().is_empty()
    {
        return format_arg_preview(cmd);
    }
    if let Some(map) = object {
        if map.is_empty() {
            return String::new();
        }
        if let Some(primary) = non_empty_str_field(
            map,
            &[
                "query",
                "skill",
                "description",
                "prompt",
                "pattern",
                "url",
                "uri",
                "name",
                "title",
                "agent_id",
                "run_id",
                "workflow_name",
                "action",
                "text",
            ],
        ) {
            return format_arg_preview(primary);
        }
        for value in map.values() {
            if let Value::String(text) = value
                && !text.trim().is_empty()
            {
                return format_arg_preview(text);
            }
        }
        if let Ok(compact) = serde_json::to_string(map) {
            return format_arg_preview(&compact);
        }
    }
    if let Some(Value::String(text)) = parsed_value {
        return format_arg_preview(text);
    }
    let trimmed = raw_input.trim();
    if trimmed == "{}" || trimmed.is_empty() {
        return String::new();
    }
    format_arg_preview(trimmed)
}

fn infer_language_from_path(file_path: &str) -> Option<String> {
    let file_name = file_path.rsplit(['/', '\\']).next().unwrap_or(file_path);
    let (_, ext) = file_name.rsplit_once('.')?;
    let lang = match ext.to_ascii_lowercase().as_str() {
        "rs" => "rust",
        "ts" | "mts" | "cts" => "typescript",
        "tsx" => "tsx",
        "js" | "mjs" | "cjs" => "javascript",
        "jsx" => "jsx",
        "py" => "python",
        "sql" => "sql",
        "json" | "jsonc" => "json",
        "md" | "mdx" => "markdown",
        "sh" | "bash" | "zsh" => "bash",
        "toml" => "toml",
        "yaml" | "yml" => "yaml",
        "css" => "css",
        "html" => "html",
        "go" => "go",
        "c" | "h" => "c",
        "cc" | "cpp" | "hpp" => "cpp",
        "swift" => "swift",
        _ => return None,
    };
    Some(lang.to_string())
}

fn extract_tool_diff(
    raw_input: &str,
    parsed_value: Option<&Value>,
    object: Option<&serde_json::Map<String, Value>>,
    explicit_file_path: Option<&str>,
) -> Option<ToolDiffPayload> {
    // Case A: structured old/new replacement pairs.
    if let Some(map) = object {
        let pair = [
            ("old_string", "new_string"),
            ("old_text", "new_text"),
            ("oldValue", "newValue"),
        ]
        .into_iter()
        .find_map(|(old_key, new_key)| {
            match (map.get(old_key), map.get(new_key)) {
                (Some(Value::String(old_val)), Some(Value::String(new_val))) => {
                    Some((old_val.as_str(), new_val.as_str()))
                }
                _ => None,
            }
        });

        if let Some((old_val, new_val)) = pair {
            let (added_lines, deleted_lines) = count_replacement_diff_lines(old_val, new_val);
            let file_path = explicit_file_path.map(ToString::to_string);
            let language = file_path.as_deref().and_then(infer_language_from_path);
            return Some(ToolDiffPayload {
                file_path,
                old_value: Some(old_val.to_string()),
                new_value: Some(new_val.to_string()),
                patch: None,
                language,
                added_lines,
                deleted_lines,
            });
        }
    }

    // Case B: Unified diff or `*** Begin Patch` block in JSON field, JSON string, or raw input.
    let mut patch_candidates: Vec<&str> = Vec::new();
    if let Some(map) = object {
        for key in ["patch", "diff", "input", "changes", "command", "cmd"] {
            if let Some(Value::String(text)) = map.get(key) {
                patch_candidates.push(text.as_str());
            }
        }
    }
    if let Some(Value::String(text)) = parsed_value {
        patch_candidates.push(text.as_str());
    }
    patch_candidates.push(raw_input);

    for candidate in patch_candidates {
        if let Some(payload) = parse_patch_candidate(candidate, explicit_file_path) {
            return Some(payload);
        }
    }

    None
}

fn split_diff_lines(text: &str) -> Vec<&str> {
    if text.is_empty() {
        return Vec::new();
    }
    let normalized = text.strip_suffix('\n').unwrap_or(text);
    normalized
        .split('\n')
        .map(|line| line.strip_suffix('\r').unwrap_or(line))
        .collect()
}

fn count_replacement_diff_lines(old_value: &str, new_value: &str) -> (u32, u32) {
    if old_value == new_value {
        return (0, 0);
    }
    let old_lines = split_diff_lines(old_value);
    let new_lines = split_diff_lines(new_value);

    let mut prefix = 0;
    while prefix < old_lines.len()
        && prefix < new_lines.len()
        && old_lines[prefix] == new_lines[prefix]
    {
        prefix += 1;
    }

    let mut suffix = 0;
    while suffix < old_lines.len() - prefix
        && suffix < new_lines.len() - prefix
        && old_lines[old_lines.len() - 1 - suffix] == new_lines[new_lines.len() - 1 - suffix]
    {
        suffix += 1;
    }

    let mid_old = &old_lines[prefix..old_lines.len() - suffix];
    let mid_new = &new_lines[prefix..new_lines.len() - suffix];

    if mid_old.is_empty() || mid_new.is_empty() {
        return (mid_new.len() as u32, mid_old.len() as u32);
    }

    if mid_old.len().saturating_mul(mid_new.len()) <= MAX_LCS_CELLS {
        let cols = mid_new.len() + 1;
        let mut prev = vec![0usize; cols];
        let mut curr = vec![0usize; cols];
        for old_line in mid_old {
            for (j, new_line) in mid_new.iter().enumerate() {
                curr[j + 1] = if old_line == new_line {
                    prev[j] + 1
                } else {
                    prev[j + 1].max(curr[j])
                };
            }
            std::mem::swap(&mut prev, &mut curr);
            curr.fill(0);
        }
        let lcs = prev[mid_new.len()];
        let added = (mid_new.len() - lcs) as u32;
        let deleted = (mid_old.len() - lcs) as u32;
        return (added, deleted);
    }

    (mid_new.len() as u32, mid_old.len() as u32)
}

fn parse_patch_candidate(
    candidate: &str,
    explicit_file_path: Option<&str>,
) -> Option<ToolDiffPayload> {
    let trimmed = candidate.trim();
    if trimmed.is_empty() {
        return None;
    }

    if let Some(begin_idx) = trimmed.find("*** Begin Patch") {
        let slice = &trimmed[begin_idx..];
        let patch_block = match slice.find("*** End Patch") {
            Some(end_idx) => &slice[..end_idx + "*** End Patch".len()],
            None => slice,
        };
        return convert_begin_patch_to_unified(patch_block, explicit_file_path);
    }

    let looks_like_unified = trimmed.starts_with("diff --git ")
        || (trimmed.starts_with("--- ") && trimmed.contains("\n+++ "))
        || (trimmed.contains("\n--- ") && trimmed.contains("\n+++ "))
        || trimmed.starts_with("@@ -")
        || trimmed.contains("\n@@ -");

    if !looks_like_unified {
        return None;
    }

    let mut detected_path: Option<String> = explicit_file_path.map(ToString::to_string);
    let mut added_lines: u32 = 0;
    let mut deleted_lines: u32 = 0;
    let mut has_old_header = false;
    let mut has_new_header = false;

    for raw_line in trimmed.lines() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if let Some(rest) = line.strip_prefix("--- ") {
            has_old_header = true;
            if detected_path.is_none() {
                detected_path = clean_unified_header_path(rest);
            }
        } else if let Some(rest) = line.strip_prefix("+++ ") {
            has_new_header = true;
            if let Some(clean) = clean_unified_header_path(rest)
                && detected_path.is_none()
            {
                detected_path = Some(clean);
            }
        } else if line.starts_with('+') {
            added_lines += 1;
        } else if line.starts_with('-') {
            deleted_lines += 1;
        }
    }

    let normalized_patch = if !has_old_header || !has_new_header {
        let label = detected_path.as_deref().unwrap_or("file");
        format!("--- a/{label}\n+++ b/{label}\n{trimmed}")
    } else {
        trimmed.replace("\r\n", "\n")
    };

    let language = detected_path.as_deref().and_then(infer_language_from_path);
    Some(ToolDiffPayload {
        file_path: detected_path,
        old_value: None,
        new_value: None,
        patch: Some(normalized_patch),
        language,
        added_lines,
        deleted_lines,
    })
}

fn clean_unified_header_path(header_rest: &str) -> Option<String> {
    let token = header_rest.split('\t').next().unwrap_or(header_rest).trim();
    if token.is_empty() || token == "/dev/null" {
        return None;
    }
    let stripped = token
        .strip_prefix("a/")
        .or_else(|| token.strip_prefix("b/"))
        .unwrap_or(token);
    if stripped.is_empty() {
        None
    } else {
        Some(stripped.to_string())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PatchFileOp {
    Update,
    Add,
    Delete,
}

fn is_standard_unified_hunk_header(line: &str) -> bool {
    let Some(rest) = line.strip_prefix("@@ -") else {
        return false;
    };
    let Some((old_part, after_old)) = rest.split_once(" +") else {
        return false;
    };
    let Some((new_part, _)) = after_old.split_once(" @@") else {
        return false;
    };
    let valid_range = |part: &str| {
        !part.is_empty() && part.chars().all(|ch| ch.is_ascii_digit() || ch == ',')
    };
    valid_range(old_part) && valid_range(new_part)
}

fn convert_begin_patch_to_unified(
    patch_block: &str,
    explicit_file_path: Option<&str>,
) -> Option<ToolDiffPayload> {
    struct FileSection {
        op: PatchFileOp,
        old_path: String,
        new_path: String,
        lines: Vec<String>,
    }

    let mut sections: Vec<FileSection> = Vec::new();
    for raw_line in patch_block.lines() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if line.starts_with("*** Begin Patch")
            || line.starts_with("*** End Patch")
            || line.starts_with("*** End of File")
        {
            continue;
        }
        if let Some(path) = line.strip_prefix("*** Update File:") {
            let trimmed_path = path.trim().to_string();
            sections.push(FileSection {
                op: PatchFileOp::Update,
                old_path: trimmed_path.clone(),
                new_path: trimmed_path,
                lines: Vec::new(),
            });
            continue;
        }
        if let Some(path) = line.strip_prefix("*** Add File:") {
            let trimmed_path = path.trim().to_string();
            sections.push(FileSection {
                op: PatchFileOp::Add,
                old_path: trimmed_path.clone(),
                new_path: trimmed_path,
                lines: Vec::new(),
            });
            continue;
        }
        if let Some(path) = line.strip_prefix("*** Delete File:") {
            let trimmed_path = path.trim().to_string();
            sections.push(FileSection {
                op: PatchFileOp::Delete,
                old_path: trimmed_path.clone(),
                new_path: trimmed_path,
                lines: Vec::new(),
            });
            continue;
        }
        if let Some(move_to) = line.strip_prefix("*** Move to:") {
            if let Some(current) = sections.last_mut() {
                current.new_path = move_to.trim().to_string();
            }
            continue;
        }
        if sections.is_empty() {
            let fallback = explicit_file_path.unwrap_or("file").to_string();
            sections.push(FileSection {
                op: PatchFileOp::Update,
                old_path: fallback.clone(),
                new_path: fallback,
                lines: Vec::new(),
            });
        }
        if let Some(current) = sections.last_mut() {
            current.lines.push(line.to_string());
        }
    }

    if sections.is_empty() {
        return None;
    }

    let first_file_path = explicit_file_path
        .map(ToString::to_string)
        .or_else(|| {
            sections
                .first()
                .map(|sec| sec.new_path.clone())
                .filter(|p| !p.is_empty())
        });

    let mut unified_out: Vec<String> = Vec::new();
    let mut total_added: u32 = 0;
    let mut total_deleted: u32 = 0;

    for section in sections {
        let old_header = match section.op {
            PatchFileOp::Add => "--- /dev/null".to_string(),
            PatchFileOp::Update | PatchFileOp::Delete => format!("--- a/{}", section.old_path),
        };
        let new_header = match section.op {
            PatchFileOp::Delete => "+++ /dev/null".to_string(),
            PatchFileOp::Update | PatchFileOp::Add => format!("+++ b/{}", section.new_path),
        };
        unified_out.push(old_header);
        unified_out.push(new_header);

        let mut hunks: Vec<(Option<String>, Vec<String>)> = Vec::new();
        for line in section.lines {
            if line.starts_with("@@") {
                hunks.push((Some(line), Vec::new()));
            } else {
                if hunks.is_empty() {
                    hunks.push((None, Vec::new()));
                }
                if let Some((_, body)) = hunks.last_mut() {
                    let normalized_line = match section.op {
                        PatchFileOp::Add if !line.starts_with('+') => format!("+{line}"),
                        PatchFileOp::Delete if !line.starts_with('-') => format!("-{line}"),
                        _ if line.is_empty() => " ".to_string(),
                        _ if line.starts_with(['+', '-', ' ', '\\']) => line,
                        _ => format!(" {line}"),
                    };
                    body.push(normalized_line);
                }
            }
        }

        let mut running_old_start: usize = 1;
        let mut running_new_start: usize = 1;

        for (raw_header, body) in hunks {
            if body.is_empty() && raw_header.is_none() {
                continue;
            }
            let mut old_count: usize = 0;
            let mut new_count: usize = 0;
            for body_line in &body {
                if body_line.starts_with('+') {
                    new_count += 1;
                    total_added += 1;
                } else if body_line.starts_with('-') {
                    old_count += 1;
                    total_deleted += 1;
                } else if body_line.starts_with(' ') {
                    old_count += 1;
                    new_count += 1;
                }
            }

            let hunk_header = match raw_header {
                Some(existing) if is_standard_unified_hunk_header(&existing) => existing,
                other => {
                    let old_start = if section.op == PatchFileOp::Add && old_count == 0 {
                        0
                    } else {
                        running_old_start
                    };
                    let new_start = if section.op == PatchFileOp::Delete && new_count == 0 {
                        0
                    } else {
                        running_new_start
                    };
                    let context_suffix = other
                        .as_deref()
                        .and_then(|hdr| hdr.strip_prefix("@@"))
                        .map(|rest| rest.trim_start_matches('@').trim())
                        .unwrap_or("");
                    if context_suffix.is_empty() {
                        format!("@@ -{old_start},{old_count} +{new_start},{new_count} @@")
                    } else {
                        format!(
                            "@@ -{old_start},{old_count} +{new_start},{new_count} @@ {context_suffix}"
                        )
                    }
                }
            };

            running_old_start += old_count.max(1);
            running_new_start += new_count.max(1);

            unified_out.push(hunk_header);
            unified_out.extend(body);
        }
    }

    let language = first_file_path
        .as_deref()
        .and_then(infer_language_from_path);

    Some(ToolDiffPayload {
        file_path: first_file_path,
        old_value: None,
        new_value: None,
        patch: Some(unified_out.join("\n")),
        language,
        added_lines: total_added,
        deleted_lines: total_deleted,
    })
}

// ---------------------------------------------------------------------------
// SQLite Read Queries
// ---------------------------------------------------------------------------

fn query_raw_session(conn: &Connection, session_id: &str) -> Result<Option<RawSessionRow>, String> {
    conn.query_row(
        "SELECT id, title, project, project_path, started_at, ended_at, git_branch,
                version, message_count, jsonl_path, source, started_by
         FROM sessions
         WHERE id = ?1",
        params![session_id],
        |row| {
            Ok(RawSessionRow {
                id: row.get(0)?,
                title: row.get(1)?,
                project: row.get(2)?,
                project_path: row.get(3)?,
                started_at: row.get(4)?,
                ended_at: row.get(5)?,
                git_branch: row.get(6)?,
                version: row.get(7)?,
                message_count: row.get(8)?,
                jsonl_path: row.get(9)?,
                source: row.get(10)?,
                started_by: row.get(11)?,
            })
        },
    )
    .optional()
    .map_err(|err| format!("Failed to query session header for {session_id}: {err}"))
}

fn map_raw_message_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<RawMessageRow> {
    Ok(RawMessageRow {
        uuid: row.get(0)?,
        session_id: row.get(1)?,
        message_type: row.get(2)?,
        parent_uuid: row.get(3)?,
        timestamp: row.get(4)?,
        role: row.get(5)?,
        text: row.get(6)?,
        model: row.get(7)?,
        is_sidechain: row.get(8)?,
        agent_id: row.get(9)?,
        input_tokens: row.get(10)?,
        output_tokens: row.get(11)?,
        cwd: row.get(12)?,
        skill: row.get(13)?,
        turn_duration_ms: row.get(14)?,
        content_type: row.get(15)?,
        is_meta: row.get(16)?,
        visibility: row.get(17)?,
        source: row.get(18)?,
        harness_kind: row.get(19)?,
    })
}

fn query_raw_main_messages(
    conn: &Connection,
    session_id: &str,
) -> Result<Vec<RawMessageRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                    m.model, m.is_sidechain, m.agent_id, m.input_tokens, m.output_tokens,
                    m.cwd, m.skill, m.turn_duration_ms, m.content_type, m.is_meta,
                    m.visibility, m.source, m.harness_kind
             FROM messages m
             WHERE m.session_id = ?1
               AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
               AND COALESCE(m.visibility, 'visible') = 'visible'
             ORDER BY m.timestamp, m.uuid",
        )
        .map_err(|err| format!("Failed to prepare main messages query for {session_id}: {err}"))?;

    let rows = stmt
        .query_map(params![session_id], map_raw_message_row)
        .map_err(|err| format!("Failed to query main messages for {session_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading message row for {session_id}: {err}"))
}

fn query_raw_main_tool_calls(
    conn: &Connection,
    session_id: &str,
) -> Result<Vec<RawToolCallRow>, String> {
    // Explicit `ORDER BY tc.rowid` preserves provider insertion order and prevents
    // SQLite's `(session_id, name)` index from sorting calls alphabetically by tool name (ADR 0007).
    let mut stmt = conn
        .prepare(
            "SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation,
                    tc.input_json, tc.file_path
             FROM messages m
             CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
             WHERE m.session_id = ?1
               AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
               AND COALESCE(m.visibility, 'visible') = 'visible'
               AND (tc.session_id = ?1 OR tc.session_id IS NULL)
             ORDER BY tc.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare tool_calls query for {session_id}: {err}"))?;

    let rows = stmt
        .query_map(params![session_id], |row| {
            Ok(RawToolCallRow {
                id: row.get(0)?,
                message_uuid: row.get(1)?,
                session_id: row.get(2)?,
                name: row.get(3)?,
                presentation: row.get(4)?,
                input_json: row.get(5)?,
                file_path: row.get(6)?,
            })
        })
        .map_err(|err| format!("Failed to query tool_calls for {session_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading tool_call row for {session_id}: {err}"))
}

fn query_raw_main_tool_results(
    conn: &Connection,
    session_id: &str,
) -> Result<Vec<RawToolResultRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content,
                    tr.file_path, tr.is_error
             FROM messages m
             CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
             WHERE m.session_id = ?1
               AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
               AND COALESCE(m.visibility, 'visible') = 'visible'
               AND (tr.session_id = ?1 OR tr.session_id IS NULL)
             ORDER BY tr.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare tool_results query for {session_id}: {err}"))?;

    let rows = stmt
        .query_map(params![session_id], |row| {
            Ok(RawToolResultRow {
                tool_use_id: row.get(0)?,
                message_uuid: row.get(1)?,
                session_id: row.get(2)?,
                content: row.get(3)?,
                file_path: row.get(4)?,
                is_error: row.get(5)?,
            })
        })
        .map_err(|err| format!("Failed to query tool_results for {session_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading tool_result row for {session_id}: {err}"))
}

fn query_raw_subagents(
    conn: &Connection,
    session_id: &str,
) -> Result<Vec<RawSubagentRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT agent_id, session_id, parent_tool_use_id, agent_type, description,
                    duration_ms, total_tokens
             FROM subagents
             WHERE session_id = ?1
             ORDER BY rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare subagents query for {session_id}: {err}"))?;

    let rows = stmt
        .query_map(params![session_id], |row| {
            Ok(RawSubagentRow {
                agent_id: row.get(0)?,
                session_id: row.get(1)?,
                parent_tool_use_id: row.get(2)?,
                agent_type: row.get(3)?,
                description: row.get(4)?,
                duration_ms: row.get(5)?,
                total_tokens: row.get(6)?,
            })
        })
        .map_err(|err| format!("Failed to query subagents for {session_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading subagent row for {session_id}: {err}"))
}

fn query_raw_workflows(
    conn: &Connection,
    session_id: &str,
) -> Result<(Vec<RawWorkflowRow>, Vec<RawWorkflowAgentRow>), String> {
    let mut wf_stmt = conn
        .prepare(
            "SELECT run_id, session_id, parent_tool_use_id, workflow_name, status,
                    duration_ms, total_tokens, agent_count
             FROM workflows
             WHERE session_id = ?1
             ORDER BY rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare workflows query for {session_id}: {err}"))?;

    let workflows = wf_stmt
        .query_map(params![session_id], |row| {
            Ok(RawWorkflowRow {
                run_id: row.get(0)?,
                session_id: row.get(1)?,
                parent_tool_use_id: row.get(2)?,
                workflow_name: row.get(3)?,
                status: row.get(4)?,
                duration_ms: row.get(5)?,
                total_tokens: row.get(6)?,
                agent_count: row.get(7)?,
                agents: Vec::new(),
            })
        })
        .map_err(|err| format!("Failed to query workflows for {session_id}: {err}"))?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading workflow row for {session_id}: {err}"))?;

    if workflows.is_empty() {
        return Ok((workflows, Vec::new()));
    }

    let mut agent_stmt = conn
        .prepare(
            "SELECT wa.agent_id, wa.run_id, wa.session_id, wa.agent_type, wa.description,
                    wa.phase, wa.label, wa.model, wa.state, wa.duration_ms, wa.tokens, wa.tool_calls
             FROM workflow_agents wa
             WHERE wa.session_id = ?1
                OR wa.run_id IN (SELECT run_id FROM workflows WHERE session_id = ?1)
             ORDER BY wa.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare workflow_agents query for {session_id}: {err}"))?;

    let workflow_agents = agent_stmt
        .query_map(params![session_id], |row| {
            Ok(RawWorkflowAgentRow {
                agent_id: row.get(0)?,
                run_id: row.get(1)?,
                session_id: row.get(2)?,
                agent_type: row.get(3)?,
                description: row.get(4)?,
                phase: row.get(5)?,
                label: row.get(6)?,
                model: row.get(7)?,
                state: row.get(8)?,
                duration_ms: row.get(9)?,
                tokens: row.get(10)?,
                tool_calls: row.get(11)?,
            })
        })
        .map_err(|err| format!("Failed to query workflow_agents for {session_id}: {err}"))?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading workflow_agent row for {session_id}: {err}"))?;

    Ok((workflows, workflow_agents))
}

fn query_raw_summaries(conn: &Connection, session_id: &str) -> Result<Vec<RawSummaryRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT CAST(id AS TEXT), session_id, timestamp, source, content, visibility,
                    input_tokens, output_tokens
             FROM summaries
             WHERE session_id = ?1
               AND COALESCE(visibility, 'visible') = 'visible'
             ORDER BY rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare summaries query for {session_id}: {err}"))?;

    let rows = stmt
        .query_map(params![session_id], |row| {
            Ok(RawSummaryRow {
                id: row.get(0)?,
                session_id: row.get(1)?,
                timestamp: row.get(2)?,
                source: row.get(3)?,
                content: row.get(4)?,
                visibility: row.get(5)?,
                input_tokens: row.get(6)?,
                output_tokens: row.get(7)?,
            })
        })
        .map_err(|err| format!("Failed to query summaries for {session_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading summary row for {session_id}: {err}"))
}

fn query_subagent_metadata(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<Option<RawSubagentRow>, String> {
    conn.query_row(
        "SELECT agent_id, session_id, parent_tool_use_id, agent_type, description,
                duration_ms, total_tokens
         FROM subagents
         WHERE agent_id = ?1
           AND (?2 = '' OR session_id = ?2)",
        params![agent_id, session_id],
        |row| {
            Ok(RawSubagentRow {
                agent_id: row.get(0)?,
                session_id: row.get(1)?,
                parent_tool_use_id: row.get(2)?,
                agent_type: row.get(3)?,
                description: row.get(4)?,
                duration_ms: row.get(5)?,
                total_tokens: row.get(6)?,
            })
        },
    )
    .optional()
    .map_err(|err| format!("Failed to query subagent metadata for {agent_id}: {err}"))
}

fn query_raw_subagent_messages(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<Vec<RawMessageRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text,
                    m.model, m.is_sidechain, m.agent_id, m.input_tokens, m.output_tokens,
                    m.cwd, m.skill, m.turn_duration_ms, m.content_type, m.is_meta,
                    m.visibility, m.source, m.harness_kind
             FROM messages m
             WHERE m.agent_id = ?1
               AND (?2 = '' OR m.session_id = ?2 OR m.session_id = ?1)
               AND COALESCE(m.visibility, 'visible') = 'visible'
             ORDER BY m.timestamp, m.uuid",
        )
        .map_err(|err| format!("Failed to prepare subagent messages query for {agent_id}: {err}"))?;

    let rows = stmt
        .query_map(params![agent_id, session_id], map_raw_message_row)
        .map_err(|err| format!("Failed to query subagent messages for {agent_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading subagent message row for {agent_id}: {err}"))
}

fn query_raw_subagent_tool_calls(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<Vec<RawToolCallRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation,
                    tc.input_json, tc.file_path
             FROM tool_calls tc
             JOIN messages m ON m.uuid = tc.message_uuid
             WHERE m.agent_id = ?1
               AND (?2 = '' OR m.session_id = ?2 OR m.session_id = ?1)
               AND COALESCE(m.visibility, 'visible') = 'visible'
             ORDER BY tc.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare subagent tool_calls query for {agent_id}: {err}"))?;

    let rows = stmt
        .query_map(params![agent_id, session_id], |row| {
            Ok(RawToolCallRow {
                id: row.get(0)?,
                message_uuid: row.get(1)?,
                session_id: row.get(2)?,
                name: row.get(3)?,
                presentation: row.get(4)?,
                input_json: row.get(5)?,
                file_path: row.get(6)?,
            })
        })
        .map_err(|err| format!("Failed to query subagent tool_calls for {agent_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading subagent tool_call row for {agent_id}: {err}"))
}

fn query_raw_subagent_tool_results(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<Vec<RawToolResultRow>, String> {
    let mut stmt = conn
        .prepare(
            "SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content,
                    tr.file_path, tr.is_error
             FROM tool_results tr
             JOIN messages m ON m.uuid = tr.message_uuid
             WHERE m.agent_id = ?1
               AND (?2 = '' OR m.session_id = ?2 OR m.session_id = ?1)
               AND COALESCE(m.visibility, 'visible') = 'visible'
             ORDER BY tr.rowid ASC",
        )
        .map_err(|err| format!("Failed to prepare subagent tool_results query for {agent_id}: {err}"))?;

    let rows = stmt
        .query_map(params![agent_id, session_id], |row| {
            Ok(RawToolResultRow {
                tool_use_id: row.get(0)?,
                message_uuid: row.get(1)?,
                session_id: row.get(2)?,
                content: row.get(3)?,
                file_path: row.get(4)?,
                is_error: row.get(5)?,
            })
        })
        .map_err(|err| format!("Failed to query subagent tool_results for {agent_id}: {err}"))?;

    rows.collect::<Result<Vec<_>, _>>()
        .map_err(|err| format!("Failed reading subagent tool_result row for {agent_id}: {err}"))
}

fn query_raw_subagents_for_scope(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<Vec<RawSubagentRow>, String> {
    let mut out = query_raw_subagents(conn, session_id)?;
    if !agent_id.is_empty() && agent_id != session_id {
        let child_subagents = query_raw_subagents(conn, agent_id)?;
        out.extend(child_subagents);
    }
    Ok(out)
}

fn query_raw_workflows_for_scope(
    conn: &Connection,
    session_id: &str,
    agent_id: &str,
) -> Result<(Vec<RawWorkflowRow>, Vec<RawWorkflowAgentRow>), String> {
    let (mut workflows, mut agents) = query_raw_workflows(conn, session_id)?;
    if !agent_id.is_empty() && agent_id != session_id {
        let (child_wf, child_agents) = query_raw_workflows(conn, agent_id)?;
        workflows.extend(child_wf);
        agents.extend(child_agents);
    }
    Ok((workflows, agents))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(uuid: &str, message_type: &str, content_type: &str, text: &str) -> RawMessageRow {
        RawMessageRow {
            uuid: uuid.to_string(),
            message_type: Some(message_type.to_string()),
            content_type: Some(content_type.to_string()),
            text: Some(text.to_string()),
            ..Default::default()
        }
    }

    #[test]
    fn preserves_thinking_and_attaches_tool_result_and_subagent_evidence() {
        let detail = assemble_session_detail_from_rows(RawSessionDetailRows {
            messages: vec![
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:00Z".into()),
                    ..msg("thinking-1", "assistant", "thinking", "reasoning")
                },
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:01Z".into()),
                    ..msg("answer-1", "assistant", "text", "answer")
                },
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:02Z".into()),
                    ..msg("tool-1", "assistant", "tool_use", "")
                },
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:03Z".into()),
                    ..msg("result-1", "user", "tool_result", "")
                },
            ],
            tool_calls: vec![RawToolCallRow {
                id: "call-1".into(),
                message_uuid: "tool-1".into(),
                name: "Agent".into(),
                input_json: Some("{\"description\":\"inspect\"}".into()),
                ..Default::default()
            }],
            tool_results: vec![RawToolResultRow {
                tool_use_id: "call-1".into(),
                message_uuid: Some("result-1".into()),
                content: Some("done".into()),
                is_error: Some(0),
                ..Default::default()
            }],
            subagents: vec![RawSubagentRow {
                agent_id: "agent-1".into(),
                parent_tool_use_id: Some("call-1".into()),
                agent_type: Some("reviewer".into()),
                description: Some("inspect".into()),
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(detail.messages.len(), 1);
        assert_eq!(detail.messages[0].uuid, "answer-1");
        assert_eq!(detail.messages[0].thinking.as_deref(), Some("reasoning"));
        assert_eq!(
            detail.messages[0].tool_calls[0].result_preview.as_deref(),
            Some("done")
        );
        assert_eq!(
            detail.messages[0].tool_calls[0]
                .subagent
                .as_ref()
                .map(|s| s.agent_id.as_str()),
            Some("agent-1")
        );
    }

    #[test]
    fn orphan_tool_results_stay_out_of_timeline_and_do_not_break_merging() {
        let detail = assemble_session_detail_from_rows(RawSessionDetailRows {
            messages: vec![
                msg("answer", "assistant", "text", "answer"),
                msg("orphan-result", "user", "tool_result", ""),
                msg("tool", "assistant", "tool_use", ""),
            ],
            tool_calls: vec![RawToolCallRow {
                id: "call".into(),
                message_uuid: "tool".into(),
                name: "Read".into(),
                input_json: Some("{\"path\":\"/tmp/file\"}".into()),
                ..Default::default()
            }],
            tool_results: vec![RawToolResultRow {
                tool_use_id: "missing-call".into(),
                message_uuid: Some(String::new()),
                content: Some("orphaned failure".into()),
                is_error: Some(1),
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(detail.messages.len(), 1);
        assert_eq!(detail.messages[0].uuid, "answer");
        assert_eq!(detail.messages[0].tool_calls.len(), 1);
        assert_eq!(detail.messages[0].tool_calls[0].id, "call");
    }

    #[test]
    fn keeps_skill_evidence_standalone_and_embeds_workflow_agents() {
        let detail = assemble_session_detail_from_rows(RawSessionDetailRows {
            messages: vec![
                msg("skill-1", "assistant", "tool_use", ""),
                RawMessageRow {
                    is_meta: Some(1),
                    ..msg("skill-md", "user", "skill_instructions", "# Skill instructions")
                },
                msg("workflow-1", "assistant", "tool_use", ""),
            ],
            tool_calls: vec![
                RawToolCallRow {
                    id: "call-skill".into(),
                    message_uuid: "skill-1".into(),
                    name: "Skill".into(),
                    presentation: Some("skill".into()),
                    input_json: Some("{\"skill\":\"obelisk\"}".into()),
                    ..Default::default()
                },
                RawToolCallRow {
                    id: "call-workflow".into(),
                    message_uuid: "workflow-1".into(),
                    name: "Workflow".into(),
                    presentation: Some("default".into()),
                    input_json: Some("{}".into()),
                    ..Default::default()
                },
            ],
            workflows: vec![RawWorkflowRow {
                run_id: "run-1".into(),
                parent_tool_use_id: Some("call-workflow".into()),
                workflow_name: Some("review".into()),
                status: Some("complete".into()),
                agents: vec![RawWorkflowAgentRow {
                    agent_id: "agent-1".into(),
                    phase: Some("review".into()),
                    label: Some("Reviewer".into()),
                    state: Some("complete".into()),
                    ..Default::default()
                }],
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(detail.messages.len(), 2);
        assert_eq!(
            detail.messages[0].skill_md.as_deref(),
            Some("# Skill instructions")
        );
        let wf = detail.messages[1].tool_calls[0]
            .workflow
            .as_ref()
            .expect("workflow attached");
        assert_eq!(wf.run_id, "run-1");
        assert_eq!(wf.agent_count, 1);
        assert_eq!(wf.agents[0].agent_id, "agent-1");
    }

    #[test]
    fn trusts_canonical_is_meta_without_parsing_text_and_filters_visibility() {
        let detail = assemble_session_detail_from_rows(RawSessionDetailRows {
            messages: vec![
                RawMessageRow {
                    is_meta: Some(0),
                    visibility: None,
                    timestamp: Some("2026-06-10T10:00:02Z".into()),
                    ..msg(
                        "b",
                        "user",
                        "text",
                        "<system-reminder>text alone does not define semantics</system-reminder>",
                    )
                },
                RawMessageRow {
                    is_meta: Some(0),
                    visibility: Some("visible".into()),
                    timestamp: Some("2026-06-10T10:00:02Z".into()),
                    ..msg("a", "user", "text", "first")
                },
                RawMessageRow {
                    visibility: Some("inactive".into()),
                    ..msg("c", "user", "text", "inactive")
                },
                RawMessageRow {
                    visibility: Some("hidden".into()),
                    ..msg("d", "user", "text", "hidden")
                },
                RawMessageRow {
                    visibility: Some("future-state".into()),
                    ..msg("e", "user", "text", "future")
                },
            ],
            summaries: vec![
                RawSummaryRow {
                    id: "sum-vis".into(),
                    content: Some("visible-summary".into()),
                    visibility: Some("visible".into()),
                    ..Default::default()
                },
                RawSummaryRow {
                    id: "sum-inact".into(),
                    content: Some("inactive-summary".into()),
                    visibility: Some("inactive".into()),
                    ..Default::default()
                },
                RawSummaryRow {
                    id: "sum-future".into(),
                    content: Some("future-summary".into()),
                    visibility: Some("future-state".into()),
                    ..Default::default()
                },
            ],
            ..Default::default()
        });

        let uuids: Vec<&str> = detail.messages.iter().map(|m| m.uuid.as_str()).collect();
        assert_eq!(uuids, vec!["a", "b"]);
        assert!(!detail.messages[1].is_meta);
        assert_eq!(detail.summaries.len(), 1);
        assert_eq!(detail.summaries[0].content, "visible-summary");
    }

    #[test]
    fn attaches_colon_think_child_even_when_sorted_after_parent_and_converts_begin_patch() {
        let patch_input = serde_json::to_string(
            "*** Begin Patch\n*** Update File: App.tsx\n@@\n-const a = 1;\n+const a = 2;\n+const b = 3;\n export default a;\n*** End Patch",
        )
        .expect("json string");

        let detail = assemble_session_detail_from_rows(RawSessionDetailRows {
            messages: vec![
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:05Z".into()),
                    ..msg("ans-1", "assistant", "text", "Applying patch.")
                },
                RawMessageRow {
                    parent_uuid: Some("ans-1".into()),
                    timestamp: Some("2026-06-10T10:00:05Z".into()),
                    ..msg("ans-1:think", "assistant", "thinking", "Child reasoning")
                },
                RawMessageRow {
                    timestamp: Some("2026-06-10T10:00:06Z".into()),
                    ..msg("tool-patch", "assistant", "tool_use", "")
                },
            ],
            tool_calls: vec![RawToolCallRow {
                id: "call-patch".into(),
                message_uuid: "tool-patch".into(),
                name: "apply_patch".into(),
                input_json: Some(patch_input),
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(detail.messages.len(), 1);
        assert_eq!(
            detail.messages[0].thinking.as_deref(),
            Some("Child reasoning")
        );
        let call = &detail.messages[0].tool_calls[0];
        assert_eq!(call.file_path.as_deref(), Some("App.tsx"));
        let diff = call.diff.as_ref().expect("extracted patch diff");
        assert_eq!(diff.language.as_deref(), Some("tsx"));
        assert_eq!(diff.added_lines, 2);
        assert_eq!(diff.deleted_lines, 1);
        let patch_text = diff.patch.as_deref().expect("unified patch text");
        assert!(patch_text.contains("--- a/App.tsx"));
        assert!(patch_text.contains("+++ b/App.tsx"));
        assert!(patch_text.contains("@@ -1,2 +1,3 @@"));
    }

    #[test]
    fn utf8_truncation_never_panics_on_cjk_or_emoji_boundaries() {
        let cjk = "启用Spotlight防护🚀".repeat(800);
        let (bounded, truncated) = truncate_utf8_chars(&cjk, MESSAGE_TEXT_CHAR_LIMIT);
        assert!(truncated);
        assert_eq!(bounded.chars().count(), MESSAGE_TEXT_CHAR_LIMIT);

        let preview = format_arg_preview(&cjk);
        assert_eq!(preview.chars().count(), ARG_PREVIEW_CHAR_LIMIT);
    }
}
