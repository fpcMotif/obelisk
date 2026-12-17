// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{HashMap, HashSet};

use crate::models::*;

#[derive(Clone)]
struct MergedWorkflowAgent {
    agent_id: String,
    run_id: String,
    phase: Option<String>,
    label: Option<String>,
    state: Option<String>,
    tokens: Option<i64>,
    duration_ms: Option<i64>,
}

fn normalize_msg_type(msg_type: Option<&str>, role: Option<&str>) -> Option<String> {
    msg_type
        .filter(|s| !s.is_empty())
        .or_else(|| role.filter(|s| !s.is_empty()))
        .map(str::to_owned)
}

fn is_visible(visibility: Option<&str>) -> bool {
    MessageVisibility::from_db_opt(visibility) == MessageVisibility::Visible
}

fn is_main_timeline_message(msg: &RawMessageRow) -> bool {
    match msg.agent_id.as_deref() {
        None | Some("") => true,
        Some(agent_id) => Some(agent_id) == msg.session_id.as_deref(),
    }
}

fn assemble_workflows(raw_workflows: &[RawWorkflowRow]) -> Vec<WorkflowDetail> {
    let mut agent_order: Vec<String> = Vec::new();
    let mut agents_by_id: HashMap<String, MergedWorkflowAgent> = HashMap::new();

    for wf in raw_workflows {
        for agent in &wf.agents {
            let effective_run_id = agent
                .run_id
                .as_deref()
                .filter(|s| !s.is_empty())
                .unwrap_or(&wf.run_id)
                .to_string();

            if let Some(existing) = agents_by_id.get_mut(&agent.agent_id) {
                if agent.run_id.as_deref().is_some_and(|s| !s.is_empty()) {
                    existing.run_id = effective_run_id;
                }
                if agent.phase.is_some() {
                    existing.phase = agent.phase.clone();
                }
                if agent.label.is_some() {
                    existing.label = agent.label.clone();
                }
                if agent.state.is_some() {
                    existing.state = agent.state.clone();
                }
                if agent.tokens.is_some() {
                    existing.tokens = agent.tokens;
                }
                if agent.duration_ms.is_some() {
                    existing.duration_ms = agent.duration_ms;
                }
            } else {
                agent_order.push(agent.agent_id.clone());
                agents_by_id.insert(
                    agent.agent_id.clone(),
                    MergedWorkflowAgent {
                        agent_id: agent.agent_id.clone(),
                        run_id: effective_run_id,
                        phase: agent.phase.clone(),
                        label: agent.label.clone(),
                        state: agent.state.clone(),
                        tokens: agent.tokens,
                        duration_ms: agent.duration_ms,
                    },
                );
            }
        }
    }

    raw_workflows
        .iter()
        .map(|wf| {
            let agents: Vec<WorkflowAgentDetail> = agent_order
                .iter()
                .filter_map(|id| agents_by_id.get(id))
                .filter(|agent| agent.run_id == wf.run_id)
                .map(|agent| WorkflowAgentDetail {
                    agent_id: agent.agent_id.clone(),
                    phase: agent.phase.clone(),
                    label: agent.label.clone(),
                    state: agent.state.clone(),
                    tokens: agent.tokens,
                    duration_ms: agent.duration_ms,
                })
                .collect();
            let agent_count = wf.agent_count.unwrap_or(agents.len());
            WorkflowDetail {
                run_id: wf.run_id.clone(),
                parent_tool_use_id: wf.parent_tool_use_id.clone(),
                workflow_name: wf.workflow_name.clone(),
                status: wf.status.clone(),
                duration_ms: wf.duration_ms,
                total_tokens: wf.total_tokens,
                agent_count,
                agents,
            }
        })
        .collect()
}

fn assemble_messages(
    detail_messages: Vec<RawMessageRow>,
    tool_calls: &[RawToolCallRow],
    tool_results: &[RawToolResultRow],
    subagents: &[RawSubagentRow],
    workflows: &[WorkflowDetail],
) -> Vec<AssembledMessage> {
    let visible_message_uuids: HashSet<&str> = detail_messages
        .iter()
        .map(|m| m.uuid.as_str())
        .filter(|u| !u.is_empty())
        .collect();

    let visible_tool_calls: Vec<&RawToolCallRow> = tool_calls
        .iter()
        .filter(|tc| {
            !tc.message_uuid.is_empty() && visible_message_uuids.contains(tc.message_uuid.as_str())
        })
        .collect();

    let visible_call_ids: HashSet<&str> =
        visible_tool_calls.iter().map(|tc| tc.id.as_str()).collect();

    let visible_tool_results: Vec<&RawToolResultRow> = tool_results
        .iter()
        .filter(|r| {
            r.message_uuid
                .as_deref()
                .is_some_and(|u| !u.is_empty() && visible_message_uuids.contains(u))
                || (r.message_uuid.as_deref().unwrap_or("").is_empty()
                    && visible_call_ids.contains(r.tool_use_id.as_str()))
        })
        .collect();

    let attached_result_message_uuids: HashSet<&str> = visible_tool_results
        .iter()
        .filter(|r| visible_call_ids.contains(r.tool_use_id.as_str()))
        .filter_map(|r| r.message_uuid.as_deref().filter(|u| !u.is_empty()))
        .collect();

    let omit_tool_result_message = |msg: &AssembledMessage| -> bool {
        msg.content_type.as_deref() == Some("tool_result")
            && (attached_result_message_uuids.contains(msg.uuid.as_str())
                || msg.text.as_deref().unwrap_or("").is_empty())
    };

    let mut results_by_call_id: HashMap<&str, ToolResultDetail> = HashMap::new();
    for r in &visible_tool_results {
        results_by_call_id.insert(
            r.tool_use_id.as_str(),
            ToolResultDetail {
                tool_use_id: r.tool_use_id.clone(),
                message_uuid: r.message_uuid.clone().unwrap_or_default(),
                session_id: r.session_id.clone().unwrap_or_default(),
                content: r.content.clone().unwrap_or_default(),
                file_path: r.file_path.clone(),
                is_error: r.is_error,
            },
        );
    }

    let mut subagents_by_call_id: HashMap<&str, SubagentRef> = HashMap::new();
    for sa in subagents {
        if let Some(call_id) = sa.parent_tool_use_id.as_deref().filter(|s| !s.is_empty()) {
            subagents_by_call_id.insert(
                call_id,
                SubagentRef {
                    agent_id: sa.agent_id.clone(),
                    agent_type: sa.agent_type.clone(),
                    description: sa.description.clone(),
                    duration_ms: sa.duration_ms,
                    total_tokens: sa.total_tokens,
                },
            );
        }
    }

    let mut workflows_by_call_id: HashMap<&str, WorkflowDetail> = HashMap::new();
    for wf in workflows {
        if let Some(call_id) = wf.parent_tool_use_id.as_deref().filter(|s| !s.is_empty()) {
            workflows_by_call_id.insert(call_id, wf.clone());
        }
    }

    let mut calls_by_message_uuid: HashMap<&str, Vec<AssembledToolCall>> = HashMap::new();
    for tc in &visible_tool_calls {
        let call = AssembledToolCall {
            id: tc.id.clone(),
            name: tc.name.clone(),
            presentation: ToolPresentationKind::from_db_opt(tc.presentation.as_deref()),
            input_json: tc.input_json.clone(),
            arg_preview: format_tool_arg_preview(tc.input_json.as_deref()),
            result: results_by_call_id.get(tc.id.as_str()).cloned(),
            subagent: subagents_by_call_id.get(tc.id.as_str()).cloned(),
            workflow: workflows_by_call_id.get(tc.id.as_str()).cloned(),
        };
        calls_by_message_uuid
            .entry(tc.message_uuid.as_str())
            .or_default()
            .push(call);
    }

    let mut raw: Vec<AssembledMessage> = detail_messages
        .into_iter()
        .map(|m| {
            let msg_type = normalize_msg_type(m.msg_type.as_deref(), m.role.as_deref());
            let tool_calls = calls_by_message_uuid
                .remove(m.uuid.as_str())
                .unwrap_or_default();
            AssembledMessage {
                uuid: m.uuid,
                msg_type,
                parent_uuid: m.parent_uuid,
                timestamp: m.timestamp,
                text: m.text,
                content_type: m.content_type,
                is_meta: m.is_meta,
                session_id: m.session_id,
                cwd: m.cwd,
                model: m.model,
                input_tokens: m.input_tokens,
                output_tokens: m.output_tokens,
                turn_duration_ms: m.turn_duration_ms,
                tool_calls,
                thinking: None,
                skill_md: None,
            }
        })
        .collect();

    let index_by_uuid: HashMap<String, usize> = raw
        .iter()
        .enumerate()
        .map(|(i, m)| (m.uuid.clone(), i))
        .collect();

    let mut attached_thinking: HashSet<String> = HashSet::new();
    for i in 0..raw.len() {
        if raw[i].msg_type.as_deref() != Some("assistant")
            || raw[i].content_type.as_deref() != Some("thinking")
        {
            continue;
        }
        let Some(parent_uuid) = raw[i].parent_uuid.as_deref().filter(|s| !s.is_empty()) else {
            continue;
        };
        let Some(&parent_idx) = index_by_uuid.get(parent_uuid) else {
            continue;
        };
        if parent_idx == i {
            continue;
        }
        if raw[parent_idx].msg_type.as_deref() != Some("assistant")
            || raw[parent_idx].content_type.as_deref() == Some("thinking")
        {
            continue;
        }
        let expected_prefix = format!("{}:think", raw[parent_idx].uuid);
        if !raw[i].uuid.starts_with(&expected_prefix) {
            continue;
        }

        let child_text = raw[i].text.clone().unwrap_or_default();
        let child_uuid = raw[i].uuid.clone();
        match &mut raw[parent_idx].thinking {
            Some(existing) if !existing.is_empty() => {
                existing.push_str("\n\n");
                existing.push_str(&child_text);
            }
            _ => {
                raw[parent_idx].thinking = Some(child_text);
            }
        }
        attached_thinking.insert(child_uuid);
    }

    let mut output: Vec<AssembledMessage> = Vec::new();
    let mut index = 0;
    while index < raw.len() {
        if attached_thinking.contains(&raw[index].uuid) || omit_tool_result_message(&raw[index]) {
            index += 1;
            continue;
        }

        if raw[index].msg_type.as_deref() == Some("assistant")
            && raw[index].content_type.as_deref() == Some("thinking")
        {
            let mut thinking_parts = vec![raw[index].text.clone().unwrap_or_default()];
            let mut next_index = index + 1;
            while next_index < raw.len()
                && !attached_thinking.contains(&raw[next_index].uuid)
                && raw[next_index].msg_type.as_deref() == Some("assistant")
                && raw[next_index].content_type.as_deref() == Some("thinking")
            {
                thinking_parts.push(raw[next_index].text.clone().unwrap_or_default());
                next_index += 1;
            }
            let joined = thinking_parts.join("\n\n");
            if next_index < raw.len()
                && raw[next_index].msg_type.as_deref() == Some("assistant")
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

        if raw[index].msg_type.as_deref() == Some("assistant")
            && raw[index].content_type.as_deref() == Some("tool_use")
        {
            let mut merged = raw[index].clone();
            let skill_only = merged.tool_calls.len() == 1
                && merged.tool_calls[0].presentation == ToolPresentationKind::Skill;
            let mut next_index = index + 1;
            while next_index < raw.len() {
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
                    && next.msg_type.as_deref() == Some("assistant")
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
        if assembled.msg_type.as_deref() == Some("assistant")
            && assembled.content_type.as_deref() != Some("tool_use")
            && assembled.content_type.as_deref() != Some("thinking")
        {
            let mut next_index = index + 1;
            while next_index < raw.len() {
                let next = &raw[next_index];
                if omit_tool_result_message(next) {
                    next_index += 1;
                    continue;
                }
                if next.msg_type.as_deref() == Some("assistant")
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

    output
}

fn sort_detail_messages(messages: &mut [RawMessageRow]) {
    messages.sort_by(|left, right| {
        let lt = left.timestamp.as_deref().unwrap_or("");
        let rt = right.timestamp.as_deref().unwrap_or("");
        lt.cmp(rt).then_with(|| left.uuid.cmp(&right.uuid))
    });
}

pub fn assemble_session_detail(rows: SessionDetailRows) -> SessionDetailSnapshot {
    let has_session = rows.session.is_some();

    let mut detail_messages: Vec<RawMessageRow> = rows
        .messages
        .into_iter()
        .filter(|m| is_visible(m.visibility.as_deref()))
        .filter(|m| !has_session || is_main_timeline_message(m))
        .collect();
    sort_detail_messages(&mut detail_messages);

    let summaries: Vec<SummaryDetail> = rows
        .summaries
        .into_iter()
        .filter(|s| is_visible(s.visibility.as_deref()))
        .map(|s| SummaryDetail {
            id: s.id,
            session_id: s.session_id.unwrap_or_default(),
            timestamp: s.timestamp,
            source: s.source.unwrap_or_default(),
            content: s.content.unwrap_or_default(),
            input_tokens: s.input_tokens,
            output_tokens: s.output_tokens,
        })
        .collect();

    let workflows = assemble_workflows(&rows.workflows);
    let messages = assemble_messages(
        detail_messages,
        &rows.tool_calls,
        &rows.tool_results,
        &rows.subagents,
        &workflows,
    );
    let items = project_timeline_items(&messages);

    SessionDetailSnapshot {
        session: rows.session,
        messages,
        items,
        workflows,
        summaries,
    }
}

pub fn assemble_subagent_detail(
    messages: Vec<RawMessageRow>,
    tool_calls: Vec<RawToolCallRow>,
    tool_results: Vec<RawToolResultRow>,
    subagents: Vec<RawSubagentRow>,
    workflows: Vec<RawWorkflowRow>,
) -> Vec<TimelineItem> {
    let mut detail_messages: Vec<RawMessageRow> = messages
        .into_iter()
        .filter(|m| is_visible(m.visibility.as_deref()))
        .collect();
    sort_detail_messages(&mut detail_messages);

    let assembled_workflows = assemble_workflows(&workflows);
    let assembled = assemble_messages(
        detail_messages,
        &tool_calls,
        &tool_results,
        &subagents,
        &assembled_workflows,
    );
    project_timeline_items(&assembled)
}

pub fn project_timeline_items(messages: &[AssembledMessage]) -> Vec<TimelineItem> {
    let mut items = Vec::with_capacity(messages.len());

    for (index, message) in messages.iter().enumerate() {
        let message_uuid = if message.uuid.is_empty() {
            format!("message-{index}")
        } else {
            message.uuid.clone()
        };

        if message.is_meta {
            items.push(TimelineItem {
                key: format!("meta:{message_uuid}"),
                anchor_uuid: message_uuid.clone(),
                message_uuid,
                kind: TimelineItemKind::Meta,
                message: message.clone(),
            });
            continue;
        }

        if message.msg_type.as_deref() != Some("user")
            && let Some(call_index) = message
                .tool_calls
                .iter()
                .position(|call| call.name == "Workflow" && call.workflow.is_some())
        {
            items.push(TimelineItem {
                key: format!("workflow:{message_uuid}"),
                anchor_uuid: message_uuid.clone(),
                message_uuid: message_uuid.clone(),
                kind: TimelineItemKind::Workflow { call_index },
                message: message.clone(),
            });
            if message.tool_calls.len() > 1 {
                items.push(TimelineItem {
                    key: format!("workflow-tools:{message_uuid}"),
                    anchor_uuid: format!("{message_uuid}-tools"),
                    message_uuid,
                    kind: TimelineItemKind::WorkflowTools {
                        excluded_call_index: call_index,
                    },
                    message: message.clone(),
                });
            }
            continue;
        }

        if message.msg_type.as_deref() == Some("assistant")
            && message.tool_calls.len() == 1
            && message.tool_calls[0].name == "Skill"
            && message.text.as_deref().unwrap_or("").is_empty()
        {
            items.push(TimelineItem {
                key: format!("skill:{message_uuid}"),
                anchor_uuid: message_uuid.clone(),
                message_uuid,
                kind: TimelineItemKind::Skill,
                message: message.clone(),
            });
            continue;
        }

        if message.msg_type.as_deref() == Some("assistant")
            && message.content_type.as_deref() == Some("thinking")
        {
            items.push(TimelineItem {
                key: format!("thinking:{message_uuid}"),
                anchor_uuid: message_uuid.clone(),
                message_uuid,
                kind: TimelineItemKind::Thinking,
                message: message.clone(),
            });
            continue;
        }

        items.push(TimelineItem {
            key: format!("message:{message_uuid}"),
            anchor_uuid: message_uuid.clone(),
            message_uuid,
            kind: TimelineItemKind::Message,
            message: message.clone(),
        });
    }

    items
}

fn truncate_chars(value: &str, max_chars: usize) -> String {
    value.chars().take(max_chars).collect()
}

pub fn format_tool_arg_preview(input_json: Option<&str>) -> String {
    const PRIORITY_KEYS: &[&str] = &[
        "file_path",
        "command",
        "path",
        "query",
        "description",
        "pattern",
        "url",
        "name",
        "title",
    ];

    let raw = input_json.unwrap_or_default().trim();
    if raw.is_empty() {
        return String::new();
    }

    match serde_json::from_str::<serde_json::Value>(raw) {
        Ok(serde_json::Value::String(s)) => truncate_chars(&s, 90),
        Ok(serde_json::Value::Object(map)) => {
            if map.is_empty() {
                return String::new();
            }
            for &key in PRIORITY_KEYS {
                if let Some(val) = map.get(key).and_then(|v| v.as_str()).filter(|s| !s.is_empty()) {
                    return truncate_chars(val, 90);
                }
            }
            for val in map.values() {
                if let Some(s) = val.as_str()
                    && !s.is_empty()
                    && s.chars().count() < 90
                {
                    return s.to_string();
                }
            }
            let serialized =
                serde_json::to_string(&map).unwrap_or_else(|_| raw.to_string());
            truncate_chars(&serialized, 90)
        }
        Ok(other) => truncate_chars(&other.to_string(), 90),
        Err(_) => truncate_chars(raw, 90),
    }
}

pub fn compute_line_diff(old_text: &str, new_text: &str, file_path: Option<String>) -> DiffBlock {
    let old_lines: Vec<&str> = old_text.split('\n').collect();
    let new_lines: Vec<&str> = new_text.split('\n').collect();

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

    let deletions = old_lines.len() - prefix - suffix;
    let additions = new_lines.len() - prefix - suffix;
    let mut lines = Vec::with_capacity(prefix + deletions + additions + suffix);

    for (index, &line) in old_lines.iter().enumerate().take(prefix) {
        lines.push(DiffLine {
            kind: DiffLineKind::Context,
            old_no: Some(index + 1),
            new_no: Some(index + 1),
            text: line.to_string(),
        });
    }
    for (index, &line) in old_lines
        .iter()
        .enumerate()
        .take(old_lines.len() - suffix)
        .skip(prefix)
    {
        lines.push(DiffLine {
            kind: DiffLineKind::Del,
            old_no: Some(index + 1),
            new_no: None,
            text: line.to_string(),
        });
    }
    for (index, &line) in new_lines
        .iter()
        .enumerate()
        .take(new_lines.len() - suffix)
        .skip(prefix)
    {
        lines.push(DiffLine {
            kind: DiffLineKind::Add,
            old_no: None,
            new_no: Some(index + 1),
            text: line.to_string(),
        });
    }
    for index in 0..suffix {
        lines.push(DiffLine {
            kind: DiffLineKind::Context,
            old_no: Some(old_lines.len() - suffix + index + 1),
            new_no: Some(new_lines.len() - suffix + index + 1),
            text: old_lines[old_lines.len() - suffix + index].to_string(),
        });
    }

    DiffBlock {
        file_path,
        additions,
        deletions,
        lines,
    }
}

fn parse_numbered_line(line: &str) -> Option<(&str, &str)> {
    let rest = line.trim_start();
    let digit_len = rest.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digit_len == 0 {
        return None;
    }
    let code = rest[digit_len..].strip_prefix('\t')?;
    let num = &rest[..digit_len];
    Some((num, code))
}

fn build_file_lines(text: &str, strip_line_numbers: bool) -> Vec<(String, String)> {
    let raw_lines: Vec<&str> = text.split('\n').collect();
    let sample_end = raw_lines.len().min(5);
    let sample = &raw_lines[..sample_end];
    let has_line_nums = strip_line_numbers
        && raw_lines.len() > 1
        && sample.iter().any(|l| parse_numbered_line(l).is_some())
        && sample
            .iter()
            .all(|l| l.is_empty() || parse_numbered_line(l).is_some());

    if has_line_nums {
        raw_lines
            .into_iter()
            .map(|line| match parse_numbered_line(line) {
                Some((num, code)) => (num.to_string(), code.to_string()),
                None => (String::new(), line.to_string()),
            })
            .collect()
    } else {
        raw_lines
            .into_iter()
            .enumerate()
            .map(|(idx, line)| ((idx + 1).to_string(), line.to_string()))
            .collect()
    }
}

fn decode_json_string_prefix(source: &str, start: usize) -> (String, usize, bool) {
    let mut value = String::new();
    let mut index = start;
    let mut complete = false;

    while index < source.len() {
        let Some(ch) = source[index..].chars().next() else {
            break;
        };
        index += ch.len_utf8();
        if ch == '"' {
            complete = true;
            break;
        }
        if ch != '\\' {
            value.push(ch);
            continue;
        }
        if index >= source.len() {
            break;
        }
        let Some(escaped) = source[index..].chars().next() else {
            break;
        };
        index += escaped.len_utf8();
        match escaped {
            'n' => value.push('\n'),
            'r' => value.push('\r'),
            't' => value.push('\t'),
            'b' => value.push('\u{0008}'),
            'f' => value.push('\u{000c}'),
            'u' => {
                if index + 4 <= source.len() && source.is_char_boundary(index + 4) {
                    let hex = &source[index..index + 4];
                    if hex.bytes().all(|b| b.is_ascii_hexdigit())
                        && let Ok(code) = u32::from_str_radix(hex, 16)
                    {
                        if let Some(decoded_ch) = char::from_u32(code) {
                            value.push(decoded_ch);
                        }
                        index += 4;
                    }
                }
            }
            other => value.push(other),
        }
    }

    (value, index, complete)
}

fn extract_input_text_blocks(raw: &str) -> (Vec<String>, bool) {
    if let Ok(serde_json::Value::Array(arr)) = serde_json::from_str::<serde_json::Value>(raw) {
        let texts: Vec<String> = arr
            .iter()
            .filter_map(|item| {
                let obj = item.as_object()?;
                if obj.get("type")?.as_str()? == "input_text" {
                    obj.get("text")?.as_str().map(str::to_owned)
                } else {
                    None
                }
            })
            .collect();
        if !texts.is_empty() {
            return (texts, false);
        }
    }

    const TYPE_MARKER: &str = "\"type\":\"input_text\"";
    const TEXT_MARKER: &str = "\"text\":\"";
    let mut texts = Vec::new();
    let mut cursor = 0;

    while cursor <= raw.len() && raw[cursor..].contains(TYPE_MARKER) {
        let Some(rel_idx) = raw[cursor..].find(TEXT_MARKER) else {
            break;
        };
        let start = cursor + rel_idx + TEXT_MARKER.len();
        let (decoded, next, complete) = decode_json_string_prefix(raw, start);
        texts.push(decoded);
        cursor = next.max(start);
        if !complete {
            break;
        }
    }

    if !texts.is_empty() {
        return (texts, true);
    }

    (vec![raw.to_string()], false)
}

struct ParsedScriptHeader<'a> {
    status: String,
    cell_id: Option<String>,
    rest: &'a str,
    matched: bool,
}

fn parse_script_header(text: &str, is_error: bool) -> ParsedScriptHeader<'_> {
    let fallback = || ParsedScriptHeader {
        status: if is_error {
            "failed".to_string()
        } else {
            "complete".to_string()
        },
        cell_id: None,
        rest: text,
        matched: false,
    };

    let Some(after_script) = text.strip_prefix("Script ") else {
        return fallback();
    };

    let (raw_status, rem) = if let Some(r) = after_script.strip_prefix("completed") {
        ("complete", r)
    } else if let Some(r) = after_script.strip_prefix("failed") {
        ("failed", r)
    } else if let Some(r) = after_script.strip_prefix("running") {
        ("running", r)
    } else {
        return fallback();
    };

    let (cell_id, rem) = if let Some(after_cell) = rem.strip_prefix(" with cell ID ") {
        let Some(nl) = after_cell.find('\n') else {
            return fallback();
        };
        if nl == 0 {
            return fallback();
        }
        (Some(after_cell[..nl].to_string()), &after_cell[nl + 1..])
    } else if let Some(after_nl) = rem.strip_prefix('\n') {
        (None, after_nl)
    } else {
        return fallback();
    };

    let Some(after_wall) = rem.strip_prefix("Wall time ") else {
        return fallback();
    };
    let Some(wall_nl) = after_wall.find('\n') else {
        return fallback();
    };
    if wall_nl == 0 {
        return fallback();
    }
    let after_wall_line = &after_wall[wall_nl + 1..];

    let Some(after_output) = after_wall_line.strip_prefix("Output:") else {
        return fallback();
    };
    let rest = after_output.strip_prefix('\n').unwrap_or(after_output);

    ParsedScriptHeader {
        status: raw_status.to_string(),
        cell_id,
        rest,
        matched: true,
    }
}

fn try_format_json(text: &str) -> Option<String> {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return None;
    }
    let value: serde_json::Value = serde_json::from_str(trimmed).ok()?;
    serde_json::to_string_pretty(&value).ok()
}

fn summarize_json_value(value: &serde_json::Value) -> String {
    match value {
        serde_json::Value::Null => "null".to_string(),
        serde_json::Value::Bool(b) => b.to_string(),
        serde_json::Value::Number(n) => n.to_string(),
        serde_json::Value::String(s) => {
            if s.starts_with("http://") || s.starts_with("https://") {
                s.clone()
            } else if s.chars().count() > 120 {
                format!("{}…", truncate_chars(s, 120))
            } else {
                s.clone()
            }
        }
        serde_json::Value::Array(arr) => {
            if arr.is_empty() {
                "[]".to_string()
            } else if arr.len() <= 4 && arr.iter().all(|v| !v.is_object() && !v.is_array()) {
                let inner: Vec<String> = arr.iter().map(summarize_json_value).collect();
                format!("[{}]", inner.join(", "))
            } else {
                format!("Array({})", arr.len())
            }
        }
        serde_json::Value::Object(obj) => format!("Object({})", obj.len()),
    }
}

pub fn format_tool_body(call: &AssembledToolCall) -> FormattedToolBody {
    let raw_input = call.input_json.as_deref().unwrap_or("");
    let parsed_input = serde_json::from_str::<serde_json::Value>(raw_input).ok();
    let output = call
        .result
        .as_ref()
        .map(|r| r.content.as_str())
        .unwrap_or("");
    let is_error = call.result.as_ref().is_some_and(|r| r.is_error);
    let output_chip = (!output.is_empty()).then(|| output.to_string());

    if let Some(serde_json::Value::Object(map)) = &parsed_input {
        const DIFF_KEY_PAIRS: &[(&str, &str)] = &[
            ("old_string", "new_string"),
            ("TargetContent", "ReplacementContent"),
            ("old_text", "new_text"),
        ];
        for &(old_key, new_key) in DIFF_KEY_PAIRS {
            if let (Some(old_str), Some(new_str)) = (
                map.get(old_key).and_then(|v| v.as_str()),
                map.get(new_key).and_then(|v| v.as_str()),
            ) {
                let file_path = map
                    .get("file_path")
                    .or_else(|| map.get("TargetFile"))
                    .or_else(|| map.get("path"))
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
                    .or_else(|| call.result.as_ref().and_then(|r| r.file_path.clone()));
                let diff = compute_line_diff(old_str, new_str, file_path);
                return FormattedToolBody::Diff {
                    diff,
                    output_chip,
                    is_error,
                };
            }
        }
    }

    if call.name == "exec" {
        let source = match &parsed_input {
            Some(serde_json::Value::String(s)) => s.clone(),
            Some(serde_json::Value::Object(map)) => map
                .get("code")
                .or_else(|| map.get("script"))
                .or_else(|| map.get("input"))
                .or_else(|| map.get("command"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string(),
            Some(_) => String::new(),
            None => raw_input.to_string(),
        };

        let (extracted_texts, extracted_truncated) = extract_input_text_blocks(output);
        let first = extracted_texts.first().map(String::as_str).unwrap_or("");
        let header = parse_script_header(first, is_error);

        let mut raw_blocks: Vec<&str> = Vec::new();
        if header.matched {
            raw_blocks.push(header.rest);
            for t in extracted_texts.iter().skip(1) {
                raw_blocks.push(t.as_str());
            }
        } else {
            for t in &extracted_texts {
                raw_blocks.push(t.as_str());
            }
        }

        let blocks: Vec<String> = raw_blocks
            .into_iter()
            .filter(|b| !b.is_empty())
            .map(|b| try_format_json(b).unwrap_or_else(|| b.to_string()))
            .collect();

        let truncated = extracted_truncated || output.chars().count() >= 10_000;

        return FormattedToolBody::CodeAct {
            source,
            status: header.status,
            cell_id: header.cell_id,
            blocks,
            truncated,
        };
    }

    if call.name == "Bash" || call.name == "shell" {
        let (command, description) = match &parsed_input {
            Some(serde_json::Value::Object(map)) => {
                let cmd = if let Some(s) = map.get("command").and_then(|v| v.as_str()) {
                    s.to_string()
                } else if let Some(arr) = map.get("command").and_then(|v| v.as_array()) {
                    arr.iter()
                        .filter_map(|v| v.as_str())
                        .collect::<Vec<_>>()
                        .join(" ")
                } else if let Some(s) = map.get("cmd").and_then(|v| v.as_str()) {
                    s.to_string()
                } else {
                    String::new()
                };
                let desc = map
                    .get("description")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned);
                (cmd, desc)
            }
            Some(serde_json::Value::String(s)) => (s.clone(), None),
            _ => (String::new(), None),
        };

        return FormattedToolBody::Terminal {
            command,
            description,
            output: output.to_string(),
            is_error,
        };
    }

    if call.name == "Read" {
        let path = parsed_input
            .as_ref()
            .and_then(|v| v.as_object())
            .and_then(|m| {
                m.get("file_path")
                    .or_else(|| m.get("path"))
                    .or_else(|| m.get("AbsolutePath"))
            })
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .or_else(|| call.result.as_ref().and_then(|r| r.file_path.clone()));
        let lines = if output.is_empty() {
            Vec::new()
        } else {
            build_file_lines(output, true)
        };
        return FormattedToolBody::FileContent {
            label: "File contents".to_string(),
            path,
            lines,
            output_chip: None,
            is_error,
        };
    }

    if call.name == "Write" {
        let map = parsed_input.as_ref().and_then(|v| v.as_object());
        let path = map
            .and_then(|m| {
                m.get("file_path")
                    .or_else(|| m.get("path"))
                    .or_else(|| m.get("TargetFile"))
            })
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .or_else(|| call.result.as_ref().and_then(|r| r.file_path.clone()));
        let content = map
            .and_then(|m| m.get("content").or_else(|| m.get("CodeContent")))
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let lines = if content.is_empty() {
            Vec::new()
        } else {
            build_file_lines(content, true)
        };
        return FormattedToolBody::FileContent {
            label: "New file".to_string(),
            path,
            lines,
            output_chip,
            is_error,
        };
    }

    let (arg_fields, pretty_input) = match &parsed_input {
        Some(serde_json::Value::Object(map)) => {
            let fields = map
                .iter()
                .map(|(k, v)| (k.clone(), summarize_json_value(v)))
                .collect();
            let pretty =
                serde_json::to_string_pretty(map).unwrap_or_else(|_| raw_input.to_string());
            (fields, pretty)
        }
        Some(serde_json::Value::String(s)) => (Vec::new(), s.clone()),
        Some(val) => {
            let pretty =
                serde_json::to_string_pretty(val).unwrap_or_else(|_| raw_input.to_string());
            (Vec::new(), pretty)
        }
        None => (Vec::new(), raw_input.to_string()),
    };

    let pretty_output = if output.is_empty() {
        None
    } else {
        Some(try_format_json(output).unwrap_or_else(|| output.to_string()))
    };

    FormattedToolBody::Structured {
        arg_fields,
        pretty_input,
        pretty_output,
        is_error,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(uuid: &str, msg_type: &str, content_type: &str, text: &str) -> RawMessageRow {
        RawMessageRow {
            uuid: uuid.to_string(),
            msg_type: Some(msg_type.to_string()),
            content_type: Some(content_type.to_string()),
            text: Some(text.to_string()),
            ..Default::default()
        }
    }

    #[test]
    fn session_assembly_preserves_thinking_and_attaches_tool_result_and_subagent_evidence() {
        let mut t1 = msg("thinking-1", "assistant", "thinking", "reasoning");
        t1.timestamp = Some("2026-06-10T10:00:00Z".into());
        let mut a1 = msg("answer-1", "assistant", "text", "answer");
        a1.timestamp = Some("2026-06-10T10:00:01Z".into());
        let mut tc_msg = msg("tool-1", "assistant", "tool_use", "");
        tc_msg.timestamp = Some("2026-06-10T10:00:02Z".into());
        let mut tr_msg = msg("result-1", "user", "tool_result", "");
        tr_msg.timestamp = Some("2026-06-10T10:00:03Z".into());

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![t1, a1, tc_msg, tr_msg],
            tool_calls: vec![RawToolCallRow {
                id: "call-1".into(),
                message_uuid: "tool-1".into(),
                name: "Agent".into(),
                input_json: Some(r#"{"description":"inspect"}"#.into()),
                ..Default::default()
            }],
            tool_results: vec![RawToolResultRow {
                tool_use_id: "call-1".into(),
                message_uuid: Some("result-1".into()),
                content: Some("done".into()),
                is_error: false,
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

        assert_eq!(snapshot.messages.len(), 1);
        let first = &snapshot.messages[0];
        assert_eq!(first.uuid, "answer-1");
        assert_eq!(first.thinking.as_deref(), Some("reasoning"));
        assert_eq!(first.tool_calls.len(), 1);
        assert_eq!(first.tool_calls[0].arg_preview, "inspect");
        assert_eq!(
            first.tool_calls[0]
                .result
                .as_ref()
                .map(|r| r.content.as_str()),
            Some("done")
        );
        assert_eq!(
            first.tool_calls[0]
                .subagent
                .as_ref()
                .map(|s| s.agent_id.as_str()),
            Some("agent-1")
        );
    }

    #[test]
    fn orphan_tool_results_stay_out_of_timeline_and_do_not_break_assistant_merging() {
        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![
                msg("answer", "assistant", "text", "answer"),
                msg("orphan-result", "user", "tool_result", ""),
                msg("tool", "assistant", "tool_use", ""),
            ],
            tool_calls: vec![RawToolCallRow {
                id: "call".into(),
                message_uuid: "tool".into(),
                name: "Read".into(),
                input_json: Some(r#"{"path":"/tmp/file"}"#.into()),
                ..Default::default()
            }],
            tool_results: vec![RawToolResultRow {
                tool_use_id: "missing-call".into(),
                message_uuid: Some(String::new()),
                content: Some("orphaned failure".into()),
                is_error: true,
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(snapshot.messages.len(), 1);
        assert_eq!(snapshot.messages[0].uuid, "answer");
        let call_ids: Vec<&str> = snapshot.messages[0]
            .tool_calls
            .iter()
            .map(|c| c.id.as_str())
            .collect();
        assert_eq!(call_ids, vec!["call"]);
    }

    #[test]
    fn session_assembly_keeps_skill_evidence_standalone_and_embeds_matching_workflow_agents() {
        let mut skill_md = msg("skill-md", "user", "skill_instructions", "# Skill instructions");
        skill_md.is_meta = true;

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![
                msg("skill-1", "assistant", "tool_use", ""),
                skill_md,
                msg("workflow-1", "assistant", "tool_use", ""),
            ],
            tool_calls: vec![
                RawToolCallRow {
                    id: "call-skill".into(),
                    message_uuid: "skill-1".into(),
                    name: "Skill".into(),
                    presentation: Some("skill".into()),
                    input_json: Some(r#"{"skill":"obelisk"}"#.into()),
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
            tool_results: vec![RawToolResultRow {
                tool_use_id: "call-workflow".into(),
                message_uuid: None,
                content: Some("complete".into()),
                is_error: false,
                ..Default::default()
            }],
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

        assert_eq!(snapshot.messages.len(), 2);
        assert_eq!(
            snapshot.messages[0].skill_md.as_deref(),
            Some("# Skill instructions")
        );
        let wf = snapshot.messages[1].tool_calls[0]
            .workflow
            .as_ref()
            .expect("workflow attached");
        assert_eq!(wf.run_id, "run-1");
        assert_eq!(wf.agent_count, 1);
        assert_eq!(
            wf.agents,
            vec![WorkflowAgentDetail {
                agent_id: "agent-1".into(),
                phase: Some("review".into()),
                label: Some("Reviewer".into()),
                state: Some("complete".into()),
                tokens: None,
                duration_ms: None,
            }]
        );
        assert_eq!(
            snapshot.messages[1].tool_calls[0]
                .result
                .as_ref()
                .map(|r| r.content.as_str()),
            Some("complete")
        );
    }

    #[test]
    fn session_assembly_trusts_canonical_classification_instead_of_parsing_provider_text() {
        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![RawMessageRow {
                uuid: "provider-owned-classification".into(),
                msg_type: Some("user".into()),
                content_type: Some("text".into()),
                is_meta: false,
                text: Some(
                    "<system-reminder>text alone does not define presentation semantics</system-reminder>"
                        .into(),
                ),
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(snapshot.messages.len(), 1);
        assert!(!snapshot.messages[0].is_meta);
    }

    #[test]
    fn canonical_ordering_is_stable_across_iteration_order() {
        let mut b = msg("b", "user", "text", "second");
        b.timestamp = Some("2026-06-10T10:00:00Z".into());
        let mut a = msg("a", "user", "text", "first");
        a.timestamp = Some("2026-06-10T10:00:00Z".into());

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![b, a],
            ..Default::default()
        });

        let uuids: Vec<&str> = snapshot.messages.iter().map(|m| m.uuid.as_str()).collect();
        assert_eq!(uuids, vec!["a", "b"]);
    }

    #[test]
    fn session_detail_remains_visible_only_across_visibility_values() {
        let make_msg = |uuid: &str, visibility: Option<&str>| RawMessageRow {
            uuid: uuid.into(),
            session_id: Some("session".into()),
            msg_type: Some("user".into()),
            timestamp: Some(format!("2026-06-10T10:00:{:02}Z", uuid.len())),
            role: Some("user".into()),
            text: Some(uuid.into()),
            content_type: Some("text".into()),
            visibility: visibility.map(str::to_owned),
            source: Some("pi".into()),
            ..Default::default()
        };
        let make_sum = |id: &str, visibility: Option<&str>| RawSummaryRow {
            id: id.into(),
            session_id: Some("session".into()),
            source: Some("pi:branch_summary".into()),
            content: Some(id.into()),
            visibility: visibility.map(str::to_owned),
            ..Default::default()
        };

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![
                make_msg("visible", Some("visible")),
                make_msg("default-vis", None),
                make_msg("inactive", Some("inactive")),
                make_msg("hidden", Some("hidden")),
                make_msg("unknown", Some("future-state")),
            ],
            summaries: vec![
                make_sum("visible-summary", Some("visible")),
                make_sum("inactive-summary", Some("inactive")),
                make_sum("hidden-summary", Some("hidden")),
                make_sum("unknown-summary", Some("future-state")),
            ],
            ..Default::default()
        });

        let texts: Vec<&str> = snapshot
            .messages
            .iter()
            .filter_map(|m| m.text.as_deref())
            .collect();
        assert_eq!(texts, vec!["visible", "default-vis"]);

        let sums: Vec<&str> = snapshot.summaries.iter().map(|s| s.content.as_str()).collect();
        assert_eq!(sums, vec!["visible-summary"]);
    }

    #[test]
    fn think_child_parts_attach_to_parent_even_when_parent_sorts_first() {
        let mut parent = msg("resp-1", "assistant", "text", "final answer");
        parent.timestamp = Some("2026-06-10T10:00:00Z".into());

        let mut think_child = msg("resp-1:thinking", "assistant", "thinking", "step 1");
        think_child.parent_uuid = Some("resp-1".into());
        think_child.timestamp = Some("2026-06-10T10:00:00Z".into());

        let mut think_child_2 = msg("resp-1:think000001", "assistant", "thinking", "step 2");
        think_child_2.parent_uuid = Some("resp-1".into());
        think_child_2.timestamp = Some("2026-06-10T10:00:00Z".into());

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![think_child_2, parent, think_child],
            ..Default::default()
        });

        assert_eq!(snapshot.messages.len(), 1);
        assert_eq!(snapshot.messages[0].uuid, "resp-1");
        assert_eq!(
            snapshot.messages[0].thinking.as_deref(),
            Some("step 2\n\nstep 1")
        );
    }

    #[test]
    fn main_timeline_scopes_out_subagent_messages_when_session_present_and_subagent_detail_keeps_them() {
        let session = SessionSummary {
            id: "sess-1".into(),
            title: None,
            project: None,
            project_path: None,
            started_at: None,
            ended_at: None,
            git_branch: None,
            version: None,
            message_count: 2,
            jsonl_path: None,
            source: "claude".into(),
        };
        let mut main_msg = msg("m-main", "user", "text", "hello");
        main_msg.session_id = Some("sess-1".into());

        let mut self_agent_msg = msg("m-self", "assistant", "text", "child-as-session");
        self_agent_msg.session_id = Some("sess-1".into());
        self_agent_msg.agent_id = Some("sess-1".into());

        let mut sub_msg = msg("m-sub", "assistant", "text", "subagent reply");
        sub_msg.session_id = Some("sess-1".into());
        sub_msg.agent_id = Some("sub-1".into());

        let snapshot = assemble_session_detail(SessionDetailRows {
            session: Some(session),
            messages: vec![main_msg, self_agent_msg, sub_msg.clone()],
            ..Default::default()
        });

        let main_uuids: Vec<&str> = snapshot.messages.iter().map(|m| m.uuid.as_str()).collect();
        assert_eq!(main_uuids, vec!["m-main", "m-self"]);

        let sub_items = assemble_subagent_detail(vec![sub_msg], vec![], vec![], vec![], vec![]);
        assert_eq!(sub_items.len(), 1);
        assert_eq!(sub_items[0].message_uuid, "m-sub");
    }

    #[test]
    fn replayed_unscoped_tool_call_cannot_steal_visible_message_tool_association() {
        let visible_msg = msg("parent-call-msg", "assistant", "tool_use", "");
        let visible_result_msg = msg("parent-result-msg", "user", "tool_result", "");

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![visible_msg, visible_result_msg],
            tool_calls: vec![
                RawToolCallRow {
                    id: "call_shared".into(),
                    message_uuid: "parent-call-msg".into(),
                    name: "exec".into(),
                    input_json: Some("\"text(\\\"parent\\\")\"".into()),
                    ..Default::default()
                },
                RawToolCallRow {
                    id: "call_shared".into(),
                    message_uuid: "replay-call-msg".into(),
                    name: "exec".into(),
                    input_json: Some("\"text(\\\"replay\\\")\"".into()),
                    ..Default::default()
                },
            ],
            tool_results: vec![
                RawToolResultRow {
                    tool_use_id: "call_shared".into(),
                    message_uuid: Some("parent-result-msg".into()),
                    content: Some("parent-done".into()),
                    is_error: false,
                    ..Default::default()
                },
                RawToolResultRow {
                    tool_use_id: "call_shared".into(),
                    message_uuid: Some("replay-result-msg".into()),
                    content: Some("replay-done".into()),
                    is_error: false,
                    ..Default::default()
                },
            ],
            ..Default::default()
        });

        assert_eq!(snapshot.messages.len(), 1);
        assert_eq!(snapshot.messages[0].tool_calls.len(), 1);
        assert_eq!(
            snapshot.messages[0].tool_calls[0].input_json.as_deref(),
            Some("\"text(\\\"parent\\\")\"")
        );
        assert_eq!(
            snapshot.messages[0].tool_calls[0]
                .result
                .as_ref()
                .map(|r| r.content.as_str()),
            Some("parent-done")
        );
    }

    #[test]
    fn consecutive_thinking_and_tool_use_merging_and_workflow_agent_dedup() {
        let mut th1 = msg("th-1", "assistant", "thinking", "part one");
        th1.timestamp = Some("2026-06-10T10:00:01Z".into());
        let mut th2 = msg("th-2", "assistant", "thinking", "part two");
        th2.timestamp = Some("2026-06-10T10:00:02Z".into());
        let mut user_break = msg("u-1", "user", "text", "interrupted");
        user_break.timestamp = Some("2026-06-10T10:00:03Z".into());
        let mut tu1 = msg("tu-1", "assistant", "tool_use", "");
        tu1.timestamp = Some("2026-06-10T10:00:04Z".into());
        let mut tu2 = msg("tu-2", "assistant", "tool_use", "merged caption");
        tu2.timestamp = Some("2026-06-10T10:00:05Z".into());

        let snapshot = assemble_session_detail(SessionDetailRows {
            messages: vec![th1, th2, user_break, tu1, tu2],
            tool_calls: vec![
                RawToolCallRow {
                    id: "c1".into(),
                    message_uuid: "tu-1".into(),
                    name: "Read".into(),
                    ..Default::default()
                },
                RawToolCallRow {
                    id: "c2".into(),
                    message_uuid: "tu-2".into(),
                    name: "Bash".into(),
                    ..Default::default()
                },
            ],
            workflows: vec![RawWorkflowRow {
                run_id: "wf-1".into(),
                agents: vec![
                    RawWorkflowAgentRow {
                        agent_id: "ag-1".into(),
                        phase: Some("plan".into()),
                        state: Some("running".into()),
                        ..Default::default()
                    },
                    RawWorkflowAgentRow {
                        agent_id: "ag-1".into(),
                        label: Some("Planner".into()),
                        state: Some("complete".into()),
                        tokens: Some(420),
                        ..Default::default()
                    },
                ],
                ..Default::default()
            }],
            ..Default::default()
        });

        assert_eq!(snapshot.messages.len(), 3);
        assert_eq!(
            snapshot.messages[0].content_type.as_deref(),
            Some("thinking")
        );
        assert_eq!(
            snapshot.messages[0].text.as_deref(),
            Some("part one\n\npart two")
        );
        assert_eq!(snapshot.messages[2].tool_calls.len(), 2);
        assert_eq!(
            snapshot.messages[2].text.as_deref(),
            Some("merged caption")
        );

        assert_eq!(snapshot.workflows.len(), 1);
        assert_eq!(snapshot.workflows[0].agent_count, 1);
        assert_eq!(
            snapshot.workflows[0].agents[0],
            WorkflowAgentDetail {
                agent_id: "ag-1".into(),
                phase: Some("plan".into()),
                label: Some("Planner".into()),
                state: Some("complete".into()),
                tokens: Some(420),
                duration_ms: None,
            }
        );
    }

    #[test]
    fn format_tool_arg_preview_truncates_cleanly_on_utf8_char_boundaries() {
        let multi_byte = "é".repeat(120);
        let input = serde_json::json!({ "command": multi_byte }).to_string();
        let preview = format_tool_arg_preview(Some(&input));
        assert_eq!(preview.chars().count(), 90);
        assert!(preview.chars().all(|c| c == 'é'));
    }

    #[test]
    fn timeline_projection_preserves_order_and_identity_of_every_navigable_root() {
        let make_assembled = |uuid: &str| AssembledMessage {
            uuid: uuid.into(),
            msg_type: Some("assistant".into()),
            parent_uuid: None,
            timestamp: None,
            text: Some("message".into()),
            content_type: Some("text".into()),
            is_meta: false,
            session_id: None,
            cwd: None,
            model: None,
            input_tokens: None,
            output_tokens: None,
            turn_duration_ms: None,
            tool_calls: Vec::new(),
            thinking: None,
            skill_md: None,
        };

        let mut meta = make_assembled("meta");
        meta.is_meta = true;

        let mut workflow = make_assembled("workflow");
        workflow.text = Some(String::new());
        workflow.tool_calls = vec![
            AssembledToolCall {
                id: "workflow-call".into(),
                name: "Workflow".into(),
                presentation: ToolPresentationKind::Default,
                input_json: None,
                arg_preview: String::new(),
                result: None,
                subagent: None,
                workflow: Some(WorkflowDetail {
                    run_id: "r1".into(),
                    parent_tool_use_id: Some("workflow-call".into()),
                    workflow_name: Some("Build".into()),
                    status: None,
                    duration_ms: None,
                    total_tokens: None,
                    agent_count: 0,
                    agents: vec![],
                }),
            },
            AssembledToolCall {
                id: "bash-call".into(),
                name: "Bash".into(),
                presentation: ToolPresentationKind::Default,
                input_json: None,
                arg_preview: String::new(),
                result: None,
                subagent: None,
                workflow: None,
            },
        ];

        let mut skill = make_assembled("skill");
        skill.text = Some(String::new());
        skill.tool_calls = vec![AssembledToolCall {
            id: "skill-call".into(),
            name: "Skill".into(),
            presentation: ToolPresentationKind::Skill,
            input_json: None,
            arg_preview: String::new(),
            result: None,
            subagent: None,
            workflow: None,
        }];

        let mut thinking = make_assembled("thinking");
        thinking.content_type = Some("thinking".into());

        let normal = make_assembled("normal");

        let items = project_timeline_items(&[meta, workflow, skill, thinking, normal]);
        let projected: Vec<(&str, &str, &TimelineItemKind)> = items
            .iter()
            .map(|item| (item.key.as_str(), item.anchor_uuid.as_str(), &item.kind))
            .collect();

        assert_eq!(
            projected,
            vec![
                ("meta:meta", "meta", &TimelineItemKind::Meta),
                (
                    "workflow:workflow",
                    "workflow",
                    &TimelineItemKind::Workflow { call_index: 0 }
                ),
                (
                    "workflow-tools:workflow",
                    "workflow-tools",
                    &TimelineItemKind::WorkflowTools {
                        excluded_call_index: 0
                    }
                ),
                ("skill:skill", "skill", &TimelineItemKind::Skill),
                ("thinking:thinking", "thinking", &TimelineItemKind::Thinking),
                ("message:normal", "normal", &TimelineItemKind::Message),
            ]
        );
    }

    #[test]
    fn compute_line_diff_matches_prefix_suffix_1_indexed_numbers() {
        let diff = compute_line_diff(
            "ctx-top\nold-a\nold-b\nctx-bot",
            "ctx-top\nnew-a\nctx-bot",
            Some("src/main.rs".into()),
        );
        assert_eq!(diff.file_path.as_deref(), Some("src/main.rs"));
        assert_eq!(diff.deletions, 2);
        assert_eq!(diff.additions, 1);
        assert_eq!(
            diff.lines,
            vec![
                DiffLine {
                    kind: DiffLineKind::Context,
                    old_no: Some(1),
                    new_no: Some(1),
                    text: "ctx-top".into(),
                },
                DiffLine {
                    kind: DiffLineKind::Del,
                    old_no: Some(2),
                    new_no: None,
                    text: "old-a".into(),
                },
                DiffLine {
                    kind: DiffLineKind::Del,
                    old_no: Some(3),
                    new_no: None,
                    text: "old-b".into(),
                },
                DiffLine {
                    kind: DiffLineKind::Add,
                    old_no: None,
                    new_no: Some(2),
                    text: "new-a".into(),
                },
                DiffLine {
                    kind: DiffLineKind::Context,
                    old_no: Some(4),
                    new_no: Some(3),
                    text: "ctx-bot".into(),
                },
            ]
        );
    }

    #[test]
    fn format_tool_body_decodes_codeact_exec_json_blocks_headers_and_truncated_envelopes() {
        let output = serde_json::json!([
            { "type": "input_text", "text": "Script completed\nWall time 0.2 seconds\nOutput:\n" },
            { "type": "input_text", "text": "{\"exit_code\":0,\"output\":\"first\\nline\"}" },
            { "type": "input_text", "text": "{\"exit_code\":1,\"output\":\"second\\nline\"}" }
        ])
        .to_string();

        let call = AssembledToolCall {
            id: "c1".into(),
            name: "exec".into(),
            presentation: ToolPresentationKind::Default,
            input_json: Some(serde_json::to_string("await task();").unwrap()),
            arg_preview: "await task();".into(),
            result: Some(ToolResultDetail {
                tool_use_id: "c1".into(),
                message_uuid: "m1".into(),
                session_id: "s1".into(),
                content: output,
                file_path: None,
                is_error: false,
            }),
            subagent: None,
            workflow: None,
        };

        match format_tool_body(&call) {
            FormattedToolBody::CodeAct {
                source,
                status,
                cell_id,
                blocks,
                truncated,
            } => {
                assert_eq!(source, "await task();");
                assert_eq!(status, "complete");
                assert_eq!(cell_id, None);
                assert!(!truncated);
                assert_eq!(blocks.len(), 2);
                assert_eq!(blocks[0], "{\n  \"exit_code\": 0,\n  \"output\": \"first\\nline\"\n}");
                assert_eq!(
                    blocks[1],
                    "{\n  \"exit_code\": 1,\n  \"output\": \"second\\nline\"\n}"
                );
            }
            other => panic!("expected CodeAct, got {other:?}"),
        }

        // Truncated input_text envelope + running cell ID test
        let truncated_raw = "[{\"type\":\"input_text\",\"text\":\"Script running with cell ID 128\\nWall time 10.0 seconds\\nOutput:\\n\"},{\"type\":\"input_text\",\"text\":\"line 1\\nline 2";
        let truncated_call = AssembledToolCall {
            result: Some(ToolResultDetail {
                tool_use_id: "c1".into(),
                message_uuid: "m1".into(),
                session_id: "s1".into(),
                content: truncated_raw.into(),
                file_path: None,
                is_error: false,
            }),
            ..call
        };
        match format_tool_body(&truncated_call) {
            FormattedToolBody::CodeAct {
                status,
                cell_id,
                blocks,
                truncated,
                ..
            } => {
                assert_eq!(status, "running");
                assert_eq!(cell_id.as_deref(), Some("128"));
                assert_eq!(blocks, vec!["line 1\nline 2"]);
                assert!(truncated);
            }
            other => panic!("expected CodeAct, got {other:?}"),
        }
    }

    #[test]
    fn format_tool_body_handles_edit_diff_read_line_numbers_and_bash() {
        let edit_call = AssembledToolCall {
            id: "e1".into(),
            name: "Edit".into(),
            presentation: ToolPresentationKind::Default,
            input_json: Some(
                r#"{"file_path":"src/lib.rs","old_string":"let a = 1;","new_string":"let a = 2;"}"#
                    .into(),
            ),
            arg_preview: "src/lib.rs".into(),
            result: Some(ToolResultDetail {
                tool_use_id: "e1".into(),
                message_uuid: "m1".into(),
                session_id: "s1".into(),
                content: "Updated".into(),
                file_path: None,
                is_error: false,
            }),
            subagent: None,
            workflow: None,
        };
        match format_tool_body(&edit_call) {
            FormattedToolBody::Diff {
                diff,
                output_chip,
                is_error,
            } => {
                assert_eq!(diff.file_path.as_deref(), Some("src/lib.rs"));
                assert_eq!(diff.additions, 1);
                assert_eq!(diff.deletions, 1);
                assert_eq!(output_chip.as_deref(), Some("Updated"));
                assert!(!is_error);
            }
            other => panic!("expected Diff, got {other:?}"),
        }

        let read_call = AssembledToolCall {
            id: "r1".into(),
            name: "Read".into(),
            presentation: ToolPresentationKind::Default,
            input_json: Some(r#"{"file_path":"README.md"}"#.into()),
            arg_preview: "README.md".into(),
            result: Some(ToolResultDetail {
                tool_use_id: "r1".into(),
                message_uuid: "m2".into(),
                session_id: "s1".into(),
                content: "  12\tfirst\n  13\tsecond".into(),
                file_path: None,
                is_error: false,
            }),
            subagent: None,
            workflow: None,
        };
        match format_tool_body(&read_call) {
            FormattedToolBody::FileContent { path, lines, .. } => {
                assert_eq!(path.as_deref(), Some("README.md"));
                assert_eq!(
                    lines,
                    vec![
                        ("12".into(), "first".into()),
                        ("13".into(), "second".into()),
                    ]
                );
            }
            other => panic!("expected FileContent, got {other:?}"),
        }

        let bash_call = AssembledToolCall {
            id: "b1".into(),
            name: "Bash".into(),
            presentation: ToolPresentationKind::Default,
            input_json: Some(r#"{"command":"echo ok","description":"check"}"#.into()),
            arg_preview: "echo ok".into(),
            result: Some(ToolResultDetail {
                tool_use_id: "b1".into(),
                message_uuid: "m3".into(),
                session_id: "s1".into(),
                content: "ok\n".into(),
                file_path: None,
                is_error: false,
            }),
            subagent: None,
            workflow: None,
        };
        match format_tool_body(&bash_call) {
            FormattedToolBody::Terminal {
                command,
                description,
                output,
                is_error,
            } => {
                assert_eq!(command, "echo ok");
                assert_eq!(description.as_deref(), Some("check"));
                assert_eq!(output, "ok\n");
                assert!(!is_error);
            }
            other => panic!("expected Terminal, got {other:?}"),
        }

        let structured_call = AssembledToolCall {
            id: "s1".into(),
            name: "CustomSearch".into(),
            presentation: ToolPresentationKind::Default,
            input_json: Some(r#"{"query":"adr 0007","limit":5}"#.into()),
            arg_preview: "adr 0007".into(),
            result: Some(ToolResultDetail {
                tool_use_id: "s1".into(),
                message_uuid: "m4".into(),
                session_id: "s1".into(),
                content: r#"{"hits":1}"#.into(),
                file_path: None,
                is_error: false,
            }),
            subagent: None,
            workflow: None,
        };
        match format_tool_body(&structured_call) {
            FormattedToolBody::Structured {
                arg_fields,
                pretty_output,
                is_error,
                ..
            } => {
                assert!(arg_fields.contains(&("query".into(), "adr 0007".into())));
                assert!(arg_fields.contains(&("limit".into(), "5".into())));
                assert_eq!(pretty_output.as_deref(), Some("{\n  \"hits\": 1\n}"));
                assert!(!is_error);
            }
            other => panic!("expected Structured, got {other:?}"),
        }
    }
}
