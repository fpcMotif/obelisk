// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashSet;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};

use obelisk_store::{
    AssembledMessage, AssembledSessionDetail, AssembledToolCall, SummaryRow, ToolPresentation,
    WorkflowRow,
};
use rune_kit::diff::FileDiff;
use serde_json::Value;

use crate::diff_format::extract_tool_diffs;

#[derive(Debug, Clone)]
pub enum PreparedToolKind {
    Diff {
        files: Vec<FileDiff>,
    },
    Terminal {
        command: String,
        description: Option<String>,
    },
    FileCode {
        path: String,
        code: String,
        language: &'static str,
    },
    Generic,
}

#[derive(Debug, Clone)]
pub struct PreparedToolCall {
    pub call: AssembledToolCall,
    pub arg_preview: String,
    pub has_error: bool,
    pub pretty_raw_input: String,
    pub kind: PreparedToolKind,
}

#[derive(Debug, Clone)]
pub enum MessageRoleKind {
    User,
    Assistant,
    Other(String),
}

#[derive(Debug, Clone)]
pub enum TimelineEntryKind {
    Meta {
        message: AssembledMessage,
        badge_label: String,
        preview: String,
    },
    Skill {
        message: AssembledMessage,
        call: Box<AssembledToolCall>,
        skill_name: String,
        skill_args: Option<String>,
        skill_md: Option<String>,
    },
    StandaloneThinking {
        message: AssembledMessage,
        preview: String,
    },
    Message {
        message: AssembledMessage,
        role_kind: MessageRoleKind,
        thinking_preview: Option<String>,
        tools: Vec<PreparedToolCall>,
    },
}

#[derive(Debug, Clone)]
pub struct TimelineEntry {
    /// Stable virtual-row key (`"msg-row-{uuid}"`).
    pub row_key: String,
    /// Primary message UUID for FTS hit / memory anchor scroll targeting.
    pub message_uuid: String,
    /// Content hash bumped whenever payloads or full-text expansions update.
    pub revision: u64,
    /// Initial virtual-list height estimate before layout measurement.
    pub base_height_estimate: f32,
    pub kind: TimelineEntryKind,
}

impl TimelineEntry {
    pub fn estimated_height(&self) -> f32 {
        self.base_height_estimate
    }
}

#[derive(Debug, Clone, Default)]
pub struct TimelineModel {
    pub entries: Vec<TimelineEntry>,
    pub summaries: Vec<SummaryRow>,
    pub unattached_workflows: Vec<WorkflowRow>,
}

impl TimelineModel {
    pub fn from_detail(detail: &AssembledSessionDetail) -> Self {
        let mut attached_workflow_runs: HashSet<&str> = HashSet::new();
        for msg in &detail.messages {
            for tc in &msg.tool_calls {
                if let Some(wf) = &tc.workflow {
                    attached_workflow_runs.insert(wf.run_id.as_str());
                }
            }
        }

        let unattached_workflows = detail
            .workflows
            .iter()
            .filter(|wf| !attached_workflow_runs.contains(wf.run_id.as_str()))
            .cloned()
            .collect();

        let mut entries = Vec::with_capacity(detail.messages.len());
        for msg in &detail.messages {
            entries.push(project_message_entry(msg));
        }

        Self {
            entries,
            summaries: detail.summaries.clone(),
            unattached_workflows,
        }
    }

    /// Replaces a lazily loaded full tool-call input JSON and recomputes its presentation.
    pub fn apply_full_tool_input(&mut self, call_id: &str, full_input: String) -> bool {
        let mut updated = false;
        for entry in &mut self.entries {
            if let TimelineEntryKind::Message { message, tools, .. } = &mut entry.kind {
                for tc in &mut message.tool_calls {
                    if tc.id == call_id {
                        tc.input_total_bytes = full_input.len();
                        tc.input_json = Some(full_input.clone());
                        tc.is_truncated_preview = false;
                    }
                }
                for prep in tools.iter_mut() {
                    if prep.call.id == call_id {
                        let mut new_call = prep.call.clone();
                        new_call.input_total_bytes = full_input.len();
                        new_call.input_json = Some(full_input.clone());
                        new_call.is_truncated_preview = false;
                        *prep = prepare_tool_call(&new_call);
                        entry.revision = entry.revision.wrapping_add(1);
                        updated = true;
                    }
                }
            }
        }
        updated
    }

    /// Replaces a lazily loaded full tool-result content and recomputes its presentation.
    pub fn apply_full_tool_result(&mut self, tool_use_id: &str, full_content: String) -> bool {
        let mut updated = false;
        for entry in &mut self.entries {
            if let TimelineEntryKind::Message { message, tools, .. } = &mut entry.kind {
                for tc in &mut message.tool_calls {
                    if tc.id == tool_use_id
                        && let Some(res) = &mut tc.result
                    {
                        res.content_total_bytes = full_content.len();
                        res.content = Some(full_content.clone());
                        res.is_truncated_preview = false;
                    }
                }
                for prep in tools.iter_mut() {
                    if prep.call.id == tool_use_id {
                        let mut new_call = prep.call.clone();
                        if let Some(res) = &mut new_call.result {
                            res.content_total_bytes = full_content.len();
                            res.content = Some(full_content.clone());
                            res.is_truncated_preview = false;
                        }
                        *prep = prepare_tool_call(&new_call);
                        entry.revision = entry.revision.wrapping_add(1);
                        updated = true;
                    }
                }
            }
        }
        updated
    }
}

fn project_message_entry(msg: &AssembledMessage) -> TimelineEntry {
    let row_key = format!("msg-row-{}", msg.uuid);
    let revision = compute_message_revision(msg);

    // 1. Visible harness/system metadata card (`is_meta == true`)
    if msg.is_meta {
        let badge_label = msg
            .harness_kind
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or("system")
            .to_uppercase();
        let preview = single_line_preview(msg.text.as_deref().unwrap_or(""), 84);
        return TimelineEntry {
            row_key,
            message_uuid: msg.uuid.clone(),
            revision,
            base_height_estimate: 44.0,
            kind: TimelineEntryKind::Meta {
                message: msg.clone(),
                badge_label,
                preview,
            },
        };
    }

    // 2. Standalone Skill invocation card (`ToolPresentation::Skill` or `Skill` with empty body)
    let body_trimmed = msg.text.as_deref().unwrap_or("").trim();
    if msg.tool_calls.len() == 1
        && body_trimmed.is_empty()
        && (msg.tool_calls[0].presentation == ToolPresentation::Skill
            || msg.tool_calls[0].name.eq_ignore_ascii_case("skill"))
    {
        let call = msg.tool_calls[0].clone();
        let (parsed_name, skill_args) = extract_skill_fields(call.input_json.as_deref());
        let skill_name = msg
            .skill
            .as_deref()
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .or(parsed_name)
            .unwrap_or_else(|| call.name.clone());
        return TimelineEntry {
            row_key,
            message_uuid: msg.uuid.clone(),
            revision,
            base_height_estimate: 56.0,
            kind: TimelineEntryKind::Skill {
                message: msg.clone(),
                call: Box::new(call),
                skill_name,
                skill_args,
                skill_md: msg.skill_md.clone(),
            },
        };
    }

    // 3. Standalone Thinking card
    if msg.effective_type == "assistant" && msg.content_type.as_deref() == Some("thinking") {
        let preview = single_line_preview(msg.text.as_deref().unwrap_or(""), 84);
        return TimelineEntry {
            row_key,
            message_uuid: msg.uuid.clone(),
            revision,
            base_height_estimate: 44.0,
            kind: TimelineEntryKind::StandaloneThinking {
                message: msg.clone(),
                preview,
            },
        };
    }

    // 4. Primary User / Assistant / System message turn
    let role_kind = match msg.effective_type.as_str() {
        "user" => MessageRoleKind::User,
        "assistant" | "" => MessageRoleKind::Assistant,
        other => MessageRoleKind::Other(other.to_uppercase()),
    };

    let thinking_preview = msg
        .thinking
        .as_deref()
        .filter(|t| !t.trim().is_empty())
        .map(|t| single_line_preview(t, 80));

    let tools: Vec<PreparedToolCall> = msg.tool_calls.iter().map(prepare_tool_call).collect();

    let text_lines = msg
        .text
        .as_deref()
        .map(|t| t.lines().count().max(1))
        .unwrap_or(0);
    let mut estimate = 58.0 + (text_lines.min(18) as f32) * 20.0;
    if thinking_preview.is_some() {
        estimate += 38.0;
    }
    for t in &tools {
        estimate += 40.0;
        if t.call.subagent.is_some() {
            estimate += 76.0;
        }
        if let Some(wf) = &t.call.workflow {
            estimate += 84.0 + (wf.agents.len() as f32) * 34.0;
        }
    }

    TimelineEntry {
        row_key,
        message_uuid: msg.uuid.clone(),
        revision,
        base_height_estimate: estimate,
        kind: TimelineEntryKind::Message {
            message: msg.clone(),
            role_kind,
            thinking_preview,
            tools,
        },
    }
}

pub fn prepare_tool_call(call: &AssembledToolCall) -> PreparedToolCall {
    let parsed_json: Option<Value> = call
        .input_json
        .as_deref()
        .and_then(|raw| serde_json::from_str::<Value>(raw).ok());

    let arg_preview = extract_arg_preview(
        parsed_json.as_ref(),
        call.input_json.as_deref(),
        call.file_path.as_deref(),
    );

    let pretty_raw_input = match &parsed_json {
        Some(v) => serde_json::to_string_pretty(v)
            .unwrap_or_else(|_| call.input_json.clone().unwrap_or_default()),
        None => call.input_json.clone().unwrap_or_default(),
    };

    let result_content = call.result.as_ref().and_then(|r| r.content.as_deref());
    let diffs = extract_tool_diffs(
        call.file_path.as_deref(),
        call.input_json.as_deref(),
        result_content,
    );

    let kind = if !diffs.is_empty() {
        PreparedToolKind::Diff { files: diffs }
    } else if let Some((command, description)) =
        extract_terminal_command(&call.name, parsed_json.as_ref())
    {
        PreparedToolKind::Terminal {
            command,
            description,
        }
    } else if let Some((path, code)) = extract_file_code(
        &call.name,
        call.file_path.as_deref(),
        parsed_json.as_ref(),
        result_content,
    ) {
        let language = rune_kit::syntax::lang_for_path(&path).unwrap_or("text");
        PreparedToolKind::FileCode {
            path,
            code,
            language,
        }
    } else {
        PreparedToolKind::Generic
    };

    PreparedToolCall {
        call: call.clone(),
        arg_preview,
        has_error: call.has_error(),
        pretty_raw_input,
        kind,
    }
}

pub fn extract_arg_preview(
    parsed_json: Option<&Value>,
    raw_input: Option<&str>,
    fallback_file_path: Option<&str>,
) -> String {
    if let Some(val) = parsed_json {
        if let Some(s) = val.as_str() {
            return single_line_preview(s, 90);
        }
        if let Some(obj) = val.as_object() {
            const PRIORITY_KEYS: &[&str] = &[
                "file_path",
                "command",
                "cmd",
                "path",
                "query",
                "description",
                "pattern",
                "url",
                "skill",
                "workflow",
                "name",
                "title",
            ];
            for key in PRIORITY_KEYS {
                if let Some(s) = obj
                    .get(*key)
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                {
                    return single_line_preview(s, 90);
                }
            }
            for v in obj.values() {
                if let Some(s) = v.as_str().filter(|s| !s.is_empty() && s.len() <= 120) {
                    return single_line_preview(s, 90);
                }
            }
        }
    }
    if let Some(fp) = fallback_file_path.filter(|s| !s.is_empty()) {
        return single_line_preview(fp, 90);
    }
    single_line_preview(raw_input.unwrap_or(""), 90)
}

fn extract_skill_fields(raw_input: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(raw) = raw_input else {
        return (None, None);
    };
    let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(raw) else {
        return (None, None);
    };
    let name = obj
        .get("skill")
        .or_else(|| obj.get("name"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let args = obj
        .get("args")
        .or_else(|| obj.get("arguments"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    (name, args)
}

fn extract_terminal_command(
    tool_name: &str,
    parsed_json: Option<&Value>,
) -> Option<(String, Option<String>)> {
    if let Some(obj) = parsed_json.and_then(Value::as_object)
        && let Some(cmd) = obj
            .get("command")
            .or_else(|| obj.get("cmd"))
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
    {
        let desc = obj
            .get("description")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .map(str::to_owned);
        return Some((cmd.to_owned(), desc));
    }
    let lower = tool_name.to_ascii_lowercase();
    if matches!(
        lower.as_str(),
        "bash" | "shell" | "exec_command" | "run_command" | "terminal"
    ) {
        return Some((tool_name.to_owned(), None));
    }
    None
}

fn extract_file_code(
    tool_name: &str,
    call_file_path: Option<&str>,
    parsed_json: Option<&Value>,
    result_content: Option<&str>,
) -> Option<(String, String)> {
    let lower = tool_name.to_ascii_lowercase();
    let is_file_tool = matches!(
        lower.as_str(),
        "read" | "write" | "read_file" | "write_file" | "view_file" | "write_to_file"
    );

    let json_path = parsed_json
        .and_then(Value::as_object)
        .and_then(|o| o.get("file_path").or_else(|| o.get("path")))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty());

    let path = call_file_path.filter(|s| !s.is_empty()).or(json_path)?;

    if !is_file_tool {
        return None;
    }

    // For write tools, prefer the written content from `input_json.content`
    if let Some(written) = parsed_json
        .and_then(Value::as_object)
        .and_then(|o| o.get("content").or_else(|| o.get("code")))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
    {
        return Some((path.to_owned(), written.to_owned()));
    }

    // For read tools, render the file text returned in `result.content`
    if let Some(read_body) = result_content.filter(|s| !s.is_empty()) {
        return Some((path.to_owned(), read_body.to_owned()));
    }

    None
}

pub fn single_line_preview(raw: &str, max_chars: usize) -> String {
    let collapsed: String = raw.split_whitespace().collect::<Vec<_>>().join(" ");
    if collapsed.chars().count() <= max_chars {
        collapsed
    } else {
        let mut out: String = collapsed
            .chars()
            .take(max_chars.saturating_sub(1))
            .collect();
        out.push('…');
        out
    }
}

fn compute_message_revision(msg: &AssembledMessage) -> u64 {
    let mut hasher = DefaultHasher::new();
    msg.uuid.hash(&mut hasher);
    msg.text.hash(&mut hasher);
    msg.thinking.hash(&mut hasher);
    msg.skill_md.hash(&mut hasher);
    msg.tool_calls.len().hash(&mut hasher);
    for tc in &msg.tool_calls {
        tc.id.hash(&mut hasher);
        tc.is_truncated_preview.hash(&mut hasher);
        tc.input_total_bytes.hash(&mut hasher);
        if let Some(res) = &tc.result {
            res.is_truncated_preview.hash(&mut hasher);
            res.content_total_bytes.hash(&mut hasher);
            res.is_error.hash(&mut hasher);
        }
    }
    hasher.finish()
}
