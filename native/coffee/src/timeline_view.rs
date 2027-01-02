// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::{BTreeMap, HashSet};
use std::path::Path;

use coffee::{Cursor, Font, Node, Role, col, list, rgb, row};
use obelisk_store::{
    AssembledMessage, AssembledToolCall, DiffBlock, DiffLineKind, FormattedToolBody,
    SessionDetailSnapshot, SessionSummary, SummaryDetail, TimelineItem, TimelineItemKind,
    WorkflowAgentDetail, WorkflowDetail, format_tool_body,
};

use crate::markdown::{measure_markdown_blocks, render_markdown_blocks};
use crate::theme::{
    ACCENT, ACCENT_DEEP, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_HOVER, BG_PANEL, BG_SELECTED,
    BORDER_HAIRLINE, DIFF_ADD_BG, DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED, FG_PRIMARY,
    FG_SUBTLE, WARNING_BG, WARNING_FG, format_duration_ms, format_timestamp_short, format_tokens,
};
use crate::ui::{action_button, badge, label, mono_label, pending, session_title};
use crate::viewer::Viewer;

const COLLAPSED_LINE_LIMIT: usize = 24;
const COLLAPSED_DIFF_LIMIT: usize = 60;
const ROW_PAD_X: f32 = 16.0;
const ROW_PAD_Y: f32 = 6.0;
const SAFETY_BUFFER: f32 = 8.0;

fn text_h(s: &str, size: f32, max_w: f32, font: Font) -> f32 {
    if s.is_empty() {
        return 0.0;
    }
    text_size_ceil(s, size, max_w.max(60.0), font)
}

fn text_size_ceil(s: &str, size: f32, max_w: f32, font: Font) -> f32 {
    coffee::text_size(s, size, max_w.max(60.0), font).h.ceil()
}

fn badge_h(text: &str) -> f32 {
    4.0 + text_size_ceil(text, 10.0, 200.0, Font::SYSTEM)
}

fn show_all_btn_h() -> f32 {
    1.0 + 12.0 + text_size_ceil("Show all 100 lines", 11.0, 240.0, Font::SYSTEM) + 2.0
}

fn tool_call_key(item_key: &str, call_ix: usize, call: &AssembledToolCall) -> String {
    format!("tool:{item_key}:{}:{call_ix}", call.id)
}

fn thinking_preview(trimmed: &str) -> (usize, String) {
    let line_count = trimmed.lines().count().max(1);
    let first_line = trimmed
        .lines()
        .next()
        .filter(|l| !l.is_empty())
        .unwrap_or("Reasoning trace")
        .chars()
        .take(88)
        .collect();
    (line_count, first_line)
}

fn meta_preview(trimmed: &str) -> String {
    trimmed
        .lines()
        .next()
        .filter(|l| !l.is_empty())
        .unwrap_or("System metadata record")
        .chars()
        .take(96)
        .collect()
}

fn skill_label_and_md(item: &TimelineItem) -> (String, &str) {
    let skill_call = item.message.tool_calls.first();
    let title = skill_call
        .map(|c| {
            if c.arg_preview.is_empty() {
                c.name.clone()
            } else {
                format!("{} · {}", c.name, c.arg_preview)
            }
        })
        .or_else(|| item.message.text.clone())
        .unwrap_or_else(|| "Skill invocation".to_owned());
    let skill_md = item
        .message
        .skill_md
        .as_deref()
        .or_else(|| {
            skill_call
                .and_then(|c| c.result.as_ref())
                .map(|r| r.content.as_str())
        })
        .unwrap_or_default()
        .trim();
    (title, skill_md)
}

fn workflow_for_item(item: &TimelineItem, call_index: usize) -> Option<&WorkflowDetail> {
    item.message
        .tool_calls
        .get(call_index)
        .and_then(|c| c.workflow.as_ref())
        .or_else(|| {
            item.message
                .tool_calls
                .iter()
                .find_map(|c| c.workflow.as_ref())
        })
}

fn group_workflow_phases(wf: &WorkflowDetail) -> BTreeMap<String, Vec<&WorkflowAgentDetail>> {
    let mut phases: BTreeMap<String, Vec<&WorkflowAgentDetail>> = BTreeMap::new();
    for agent in &wf.agents {
        let phase = agent
            .phase
            .as_deref()
            .filter(|p| !p.is_empty())
            .unwrap_or("Execution")
            .to_owned();
        phases.entry(phase).or_default().push(agent);
    }
    phases
}

fn measure_thinking_card(thinking: &str, expanded: bool, card_w: f32) -> f32 {
    let trimmed = thinking.trim();
    let header_h =
        (12.0 + badge_h("Thinking").max(text_size_ceil("▸", 11.5, 200.0, Font::SYSTEM))).max(28.0);
    let mut h = 2.0 + header_h;
    if expanded && !trimmed.is_empty() {
        let body_w = (card_w - 2.0 - 24.0).max(60.0);
        h += 1.0 + 16.0 + text_h(trimmed, 12.0, body_w, Font::SYSTEM) + 2.0;
    }
    h
}

fn measure_meta_card(item: &TimelineItem, expanded: bool, card_w: f32) -> f32 {
    let trimmed = item.message.text.as_deref().unwrap_or_default().trim();
    let header_h =
        (12.0 + badge_h("System").max(text_size_ceil("▸", 11.5, 200.0, Font::SYSTEM))).max(28.0);
    let mut h = 2.0 + header_h;
    if expanded && !trimmed.is_empty() {
        let body_w = (card_w - 2.0 - 24.0).max(60.0);
        h += 1.0 + 16.0 + text_h(trimmed, 11.5, body_w, Font::MONO) + 2.0;
    }
    h
}

fn measure_skill_card(item: &TimelineItem, expanded: bool, card_w: f32) -> f32 {
    let (_, skill_md) = skill_label_and_md(item);
    let header_h =
        (16.0 + badge_h("Skill").max(text_size_ceil("Skill", 12.0, 200.0, Font::SYSTEM))).max(32.0);
    let mut h = 2.0 + header_h;
    if expanded && !skill_md.is_empty() {
        let body_w = (card_w - 2.0 - 24.0).max(60.0);
        h += 1.0 + 20.0 + measure_markdown_blocks(skill_md, body_w) + 2.0;
    }
    h
}

fn measure_workflow_detail_card(wf: &WorkflowDetail) -> f32 {
    let header_h =
        badge_h("Workflow").max(text_size_ceil("Workflow Run", 12.5, 300.0, Font::SYSTEM));
    let mut h = 2.0 + 24.0 + header_h.max(20.0);
    let phases = group_workflow_phases(wf);
    if !phases.is_empty() {
        h += 8.0;
        let phase_hdr_h =
            (8.0 + text_size_ceil("Phase: Execution", 10.5, 300.0, Font::SYSTEM)).max(22.0) + 1.0;
        let agent_row_h = (8.0 + text_size_ceil("agent", 11.0, 200.0, Font::MONO)).max(22.0);
        for (idx, agents) in phases.values().enumerate() {
            if idx > 0 {
                h += 6.0;
            }
            h += 2.0 + phase_hdr_h + agent_row_h * agents.len() as f32;
        }
    }
    h
}

fn measure_formatted_tool_body(body: &FormattedToolBody, show_all: bool, body_w: f32) -> f32 {
    let padded_w = (body_w - 24.0).max(60.0);
    match body {
        FormattedToolBody::Diff { diff, .. } => {
            let total_lines = diff.lines.len();
            let visible_count = if show_all {
                total_lines
            } else {
                total_lines.min(COLLAPSED_DIFF_LIMIT)
            };
            let hdr_h = (12.0 + text_size_ceil("+1 -1", 11.0, 200.0, Font::MONO)).max(26.0) + 1.0;
            let text_w = (body_w - 20.0 - 74.0 - 14.0).max(60.0);
            let lines_h: f32 = diff
                .lines
                .iter()
                .take(visible_count)
                .map(|line| text_h(&line.text, 11.5, text_w, Font::MONO).max(16.0) + 2.0)
                .sum();
            let btn_h = if total_lines > COLLAPSED_DIFF_LIMIT {
                show_all_btn_h()
            } else {
                0.0
            };
            hdr_h + lines_h + btn_h
        }
        FormattedToolBody::Terminal {
            command,
            description,
            output,
            ..
        } => {
            let mut h = 0.0_f32;
            if let Some(desc) = description.as_deref().filter(|d| !d.is_empty()) {
                h += 8.0 + text_h(desc, 11.0, padded_w, Font::SYSTEM) + 2.0;
            }
            let cmd = format!("$ {command}");
            h += 16.0 + 1.0 + text_h(&cmd, 11.5, padded_w, Font::MONO) + 2.0;
            let lines: Vec<&str> = output.lines().collect();
            let total = lines.len();
            if !output.is_empty() {
                let sample = if show_all || total <= COLLAPSED_LINE_LIMIT {
                    std::borrow::Cow::Borrowed(output.as_str())
                } else {
                    std::borrow::Cow::Owned(lines[..COLLAPSED_LINE_LIMIT].join("\n"))
                };
                if !sample.is_empty() {
                    h += 16.0 + text_h(&sample, 11.5, padded_w, Font::MONO) + 2.0;
                }
            }
            if total > COLLAPSED_LINE_LIMIT {
                h += show_all_btn_h();
            }
            h
        }
        FormattedToolBody::CodeAct { source, blocks, .. } => {
            let mut h = (12.0 + badge_h("truncated").max(16.0)).max(28.0) + 1.0;
            let numbered_js: String = source
                .lines()
                .enumerate()
                .map(|(i, l)| format!("{:>3} │ {l}", i + 1))
                .collect::<Vec<_>>()
                .join("\n");
            if !numbered_js.is_empty() {
                h += 16.0 + text_h(&numbered_js, 11.5, padded_w, Font::MONO) + 2.0;
            }
            for blk in blocks {
                h += 1.0 + 16.0 + text_h(blk, 11.0, padded_w, Font::MONO) + 2.0;
            }
            h
        }
        FormattedToolBody::FileContent { lines, .. } => {
            let total = lines.len();
            let visible = if show_all {
                total
            } else {
                total.min(COLLAPSED_LINE_LIMIT)
            };
            let mut h =
                (12.0 + text_size_ceil("File contents", 11.0, 200.0, Font::SYSTEM)).max(26.0) + 1.0;
            if visible > 0 {
                let rendered: String = lines
                    .iter()
                    .take(visible)
                    .map(|(no, txt)| format!("{no:>4} │ {txt}"))
                    .collect::<Vec<_>>()
                    .join("\n");
                h += 16.0 + text_h(&rendered, 11.5, padded_w, Font::MONO) + 2.0;
            }
            if total > COLLAPSED_LINE_LIMIT {
                h += show_all_btn_h();
            }
            h
        }
        FormattedToolBody::Structured {
            arg_fields,
            pretty_input,
            pretty_output,
            ..
        } => {
            let mut h = 0.0_f32;
            if !arg_fields.is_empty() {
                let val_w = (padded_w - 110.0 - 8.0).max(60.0);
                let rows_h: f32 = arg_fields
                    .iter()
                    .map(|(k, v)| {
                        let kh = text_h(k, 11.0, 110.0, Font::MONO);
                        let vh = text_h(v, 11.0, val_w, Font::MONO);
                        kh.max(vh).max(14.0)
                    })
                    .sum();
                let gaps = 4.0 * arg_fields.len().saturating_sub(1) as f32;
                h += 16.0 + rows_h + gaps;
            } else if !pretty_input.trim().is_empty() {
                h += 16.0 + text_h(pretty_input, 11.0, padded_w, Font::MONO) + 2.0;
            }
            let out_str = pretty_output.as_deref().unwrap_or_default();
            let out_lines: Vec<&str> = out_str.lines().collect();
            let total_out_lines = out_lines.len();
            let shown_out = if show_all || total_out_lines <= COLLAPSED_LINE_LIMIT {
                out_str.to_owned()
            } else {
                out_lines[..COLLAPSED_LINE_LIMIT].join("\n")
            };
            if !shown_out.trim().is_empty() {
                h += 1.0 + 16.0 + text_h(&shown_out, 11.0, padded_w, Font::MONO) + 2.0;
            }
            if total_out_lines > COLLAPSED_LINE_LIMIT {
                h += show_all_btn_h();
            }
            h
        }
    }
}

fn measure_tool_call_card(
    call: &AssembledToolCall,
    item_key: &str,
    call_ix: usize,
    expanded_keys: &HashSet<String>,
    card_w: f32,
) -> f32 {
    let key = tool_call_key(item_key, call_ix, call);
    let expanded = expanded_keys.contains(&key);
    let name_h = 4.0 + text_size_ceil(&call.name, 11.0, 240.0, Font::MONO);
    let header_min = if call.subagent.is_some() { 32.0 } else { 28.0 };
    let header_h = (12.0 + name_h).max(header_min);
    let mut h = 2.0 + header_h;
    if expanded {
        let full_lines_key = format!("{key}:all-lines");
        let show_all = expanded_keys.contains(&full_lines_key);
        let formatted = format_tool_body(call);
        let body_w = (card_w - 2.0).max(80.0);
        h += 1.0 + measure_formatted_tool_body(&formatted, show_all, body_w);
    }
    h
}

pub fn measure_timeline_item(
    item: &TimelineItem,
    expanded_keys: &HashSet<String>,
    pane_w: f32,
) -> f32 {
    let card_w = (pane_w - ROW_PAD_X * 2.0).max(120.0);
    let card_h = match &item.kind {
        TimelineItemKind::Meta => {
            let key = format!("meta:{}", item.key);
            measure_meta_card(item, expanded_keys.contains(&key), card_w)
        }
        TimelineItemKind::Thinking => {
            let key = format!("thinking-standalone:{}", item.key);
            let body = item
                .message
                .thinking
                .as_deref()
                .or(item.message.text.as_deref())
                .unwrap_or_default();
            measure_thinking_card(body, expanded_keys.contains(&key), card_w)
        }
        TimelineItemKind::Skill => {
            let key = format!("skill:{}", item.key);
            measure_skill_card(item, expanded_keys.contains(&key), card_w)
        }
        TimelineItemKind::Workflow { call_index } => match workflow_for_item(item, *call_index) {
            Some(wf) => measure_workflow_detail_card(wf),
            None => {
                2.0 + 24.0 + text_size_ceil("Workflow execution record", 12.0, card_w, Font::SYSTEM)
            }
        },
        TimelineItemKind::WorkflowTools {
            excluded_call_index,
        } => {
            let inner_w = (card_w - 2.0 - 24.0).max(80.0);
            let calls: Vec<(usize, &AssembledToolCall)> = item
                .message
                .tool_calls
                .iter()
                .enumerate()
                .filter(|(i, _)| *i != *excluded_call_index)
                .collect();
            let mut h = 2.0 + 24.0;
            for (pos, (call_ix, call)) in calls.iter().enumerate() {
                if pos > 0 {
                    h += 6.0;
                }
                h += measure_tool_call_card(call, &item.key, *call_ix, expanded_keys, inner_w);
            }
            h
        }
        TimelineItemKind::Message => {
            let msg = &item.message;
            let is_prompt = msg.msg_type.as_deref() == Some("user");
            let accent_w = if is_prompt { 3.5 } else { 0.0 };
            let inner_w = (card_w - 2.0 - accent_w - 28.0).max(80.0);
            let header_h = badge_h("Matched Evidence")
                .max(text_size_ceil("Prompt", 12.0, 200.0, Font::SYSTEM))
                .max(18.0);
            let mut sections = 1_usize;
            let mut body_h = header_h;
            if let Some(thinking) = msg.thinking.as_deref().filter(|t| !t.trim().is_empty()) {
                let key = format!("msg-think:{}", item.key);
                sections += 1;
                body_h += measure_thinking_card(thinking, expanded_keys.contains(&key), inner_w);
            }
            if let Some(body_text) = msg.text.as_deref().map(str::trim).filter(|t| !t.is_empty()) {
                sections += 1;
                body_h += measure_markdown_blocks(body_text, inner_w) + 2.0;
            }
            if !msg.tool_calls.is_empty() {
                sections += 1;
                let mut tools_h = 0.0_f32;
                for (call_ix, call) in msg.tool_calls.iter().enumerate() {
                    if call_ix > 0 {
                        tools_h += 6.0;
                    }
                    tools_h +=
                        measure_tool_call_card(call, &item.key, call_ix, expanded_keys, inner_w);
                }
                body_h += tools_h;
            }
            let gaps = 10.0 * sections.saturating_sub(1) as f32;
            2.0 + 28.0 + body_h + gaps
        }
    };
    (ROW_PAD_Y * 2.0 + card_h + SAFETY_BUFFER).ceil()
}

impl Viewer {
    pub fn render_timeline_pane(&self) -> Node {
        let Some(detail) = self.detail.as_ref() else {
            return pending("no-selection", "Choose a session to read it.");
        };
        let Some(session) = detail.session.as_ref() else {
            return pending("no-selection", "Choose a session to read it.");
        };
        let items = self.active_items();
        let mut pane = col()
            .key("session-detail")
            .grow()
            .min_w(0)
            .h_full()
            .bg(rgb(BG_APP))
            .child(self.render_session_header(session, detail));

        if !self.subagent_stack.is_empty() {
            pane = pane.child(self.render_subagent_drilldown_banner(Some(session)));
        }

        if items.is_empty() {
            pane.child(pending(
                "timeline-empty",
                "No visible timeline evidence items in this scope.",
            ))
        } else {
            pane.child(
                list(items.len())
                    .key("timeline")
                    .grow()
                    .indicators()
                    .item_heights(|v: &Viewer, i| v.timeline_row_height(i))
                    .item(|v: &Viewer, i| v.render_timeline_row(i)),
            )
        }
    }

    fn render_session_header(
        &self,
        session: &SessionSummary,
        detail: &SessionDetailSnapshot,
    ) -> Node {
        let started = format_timestamp_short(session.started_at.as_deref());
        let ended = format_timestamp_short(session.ended_at.as_deref());
        let (in_sum, out_sum) = detail.messages.iter().fold((0_i64, 0_i64), |(ai, ao), m| {
            (
                ai + m.input_tokens.unwrap_or(0).max(0),
                ao + m.output_tokens.unwrap_or(0).max(0),
            )
        });

        let mut title_row = row()
            .w_full()
            .items_center()
            .justify_between()
            .gap(12)
            .child(
                label(session_title(session), 15.0, FG_PRIMARY)
                    .bold()
                    .truncate()
                    .grow()
                    .min_w(0)
                    .key("detail-title"),
            );
        if let Some(path) = session.jsonl_path.as_ref().filter(|p| !p.is_empty()) {
            let reveal_path = path.clone();
            title_row = title_row.child(
                action_button("reveal-transcript-btn", "Reveal Transcript", false).on_click(
                    move |v: &mut Viewer, _, _| {
                        v.reveal_filesystem_path(Path::new(&reveal_path));
                    },
                ),
            );
        }

        let mut about_row = row()
            .key("detail-about")
            .w_full()
            .wrap()
            .gap(8)
            .items_center()
            .child(badge(&session.source, ACCENT_SOFT_BG, ACCENT));
        if let Some(project) = session.project.as_deref().filter(|p| !p.is_empty()) {
            about_row = about_row.child(badge(project, BG_CARD, FG_PRIMARY));
        }
        if let Some(branch) = session.git_branch.as_deref().filter(|b| !b.is_empty()) {
            about_row = about_row.child(
                row()
                    .shrink(0.0)
                    .px(6)
                    .py(2)
                    .rounded(4)
                    .items_center()
                    .bg(rgb(BG_CARD))
                    .child(mono_label(format!("⎇ {branch}"), 10.5, FG_MUTED)),
            );
        }
        about_row = about_row
            .child(label(format!("{started} → {ended}"), 11.0, FG_SUBTLE))
            .child(label(
                format!("· {} messages", session.message_count),
                11.0,
                FG_MUTED,
            ));
        if in_sum + out_sum > 0 {
            about_row = about_row.child(label(
                format!(
                    "· {} in / {} out",
                    format_tokens(in_sum),
                    format_tokens(out_sum)
                ),
                11.0,
                FG_MUTED,
            ));
        }

        let mut header = col()
            .key("session-header")
            .shrink(0.0)
            .w_full()
            .bg(rgb(BG_PANEL))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .px(16)
            .py(12)
            .gap(8)
            .child(title_row)
            .child(about_row);

        if !detail.summaries.is_empty() {
            let mut card = col()
                .w_full()
                .rounded(6)
                .bg(rgb(BG_CARD))
                .border(1, rgb(BORDER_HAIRLINE))
                .child(
                    row()
                        .key("toggle-session-summaries")
                        .ax(Role::Button)
                        .label(format!(
                            "Compaction / Session Summaries ({})",
                            detail.summaries.len()
                        ))
                        .w_full()
                        .items_center()
                        .gap(6)
                        .px(12)
                        .py(6)
                        .cursor(Cursor::Pointer)
                        .hover(|n| n.bg(rgb(BG_HOVER)))
                        .on_click(|v: &mut Viewer, _, _| {
                            v.summaries_expanded = !v.summaries_expanded;
                        })
                        .child(label(
                            if self.summaries_expanded {
                                "▾"
                            } else {
                                "▸"
                            },
                            10.5,
                            ACCENT,
                        ))
                        .child(
                            label(
                                format!(
                                    "Compaction / Session Summaries ({})",
                                    detail.summaries.len()
                                ),
                                11.5,
                                FG_PRIMARY,
                            )
                            .medium(),
                        ),
                );
            if self.summaries_expanded {
                card = card.child(
                    col()
                        .w_full()
                        .gap(8)
                        .px(12)
                        .pb(10)
                        .pt(6)
                        .border_t(1, rgb(BORDER_HAIRLINE))
                        .children(detail.summaries.iter().map(render_summary_card)),
                );
            }
            header = header.child(card);
        }

        header
    }

    fn render_subagent_drilldown_banner(&self, session_opt: Option<&SessionSummary>) -> Node {
        let Some(sub) = self.subagent_stack.last() else {
            return row();
        };
        let root_title = session_opt
            .and_then(|s| s.title.as_deref())
            .filter(|t| !t.trim().is_empty())
            .unwrap_or("Session");
        let sub_type = sub
            .agent_type
            .as_deref()
            .filter(|t| !t.is_empty())
            .unwrap_or("subagent");
        let breadcrumb = format!("{root_title}  ›  Subagent: {sub_type} ({})", sub.agent_id);
        let stats_chip = match (sub.duration_ms, sub.total_tokens) {
            (Some(d), Some(t)) => Some(format!("{} · {}", format_duration_ms(d), format_tokens(t))),
            (Some(d), None) => Some(format_duration_ms(d)),
            (None, Some(t)) => Some(format_tokens(t)),
            (None, None) => None,
        };

        let mut left = col()
            .grow()
            .min_w(0)
            .gap(2)
            .child(label(breadcrumb, 12.0, FG_PRIMARY).bold().truncate());
        if let Some(desc) = sub.description.as_deref().filter(|d| !d.is_empty()) {
            left = left.child(label(desc, 11.0, FG_MUTED).truncate());
        }

        let mut banner = row()
            .key("subagent-banner")
            .shrink(0.0)
            .w_full()
            .items_center()
            .justify_between()
            .gap(12)
            .bg(rgb(ACCENT_SOFT_BG))
            .border_b(1, rgb(ACCENT))
            .px(16)
            .py(8)
            .child(left);
        if let Some(chip) = stats_chip {
            banner = banner.child(badge(chip, BG_CARD, FG_MUTED));
        }
        banner.child(
            action_button("subagent-back-btn", "← Back to Session (Esc)", false).on_click(
                |v: &mut Viewer, _, _| {
                    v.pop_subagent();
                },
            ),
        )
    }

    fn render_timeline_row(&self, i: usize) -> Node {
        let items = self.active_items();
        let h = self.timeline_row_height(i);
        let Some(item) = items.get(i) else {
            return row().h(h);
        };
        let is_highlighted = self.highlighted_message_uuid.as_deref().is_some_and(|u| {
            item.anchor_uuid == u || item.message_uuid == u || item.message.uuid == u
        });
        let card = match &item.kind {
            TimelineItemKind::Meta => self.render_meta_card(i, item),
            TimelineItemKind::Thinking => self.render_standalone_thinking_card(i, item),
            TimelineItemKind::Skill => self.render_skill_card(i, item),
            TimelineItemKind::Workflow { call_index } => {
                self.render_workflow_item_card(item, *call_index)
            }
            TimelineItemKind::WorkflowTools {
                excluded_call_index,
            } => self.render_workflow_tools_card(i, item, *excluded_call_index),
            TimelineItemKind::Message => self.render_message_card(i, item, is_highlighted),
        };
        col()
            .key(format!("item-{}", item.key))
            .w_full()
            .h(h)
            .px(ROW_PAD_X)
            .py(ROW_PAD_Y)
            .clip()
            .child(card)
    }

    fn render_meta_card(&self, ix: usize, item: &TimelineItem) -> Node {
        let key = format!("meta:{}", item.key);
        let expanded = self.expanded_keys.contains(&key);
        let trimmed = item.message.text.as_deref().unwrap_or_default().trim();
        let preview = meta_preview(trimmed);
        let ts = format_timestamp_short(item.message.timestamp.as_deref());
        let toggle_key = key.clone();

        let mut card = col()
            .w_full()
            .rounded(6)
            .bg(rgb(BG_PANEL))
            .border(1, rgb(BORDER_HAIRLINE))
            .child(
                row()
                    .key(format!("toggle-{key}"))
                    .ax(Role::Button)
                    .label(&preview)
                    .w_full()
                    .items_center()
                    .justify_between()
                    .gap(8)
                    .px(12)
                    .py(6)
                    .cursor(Cursor::Pointer)
                    .hover(|n| n.bg(rgb(BG_HOVER)))
                    .on_click(move |v: &mut Viewer, _, _| {
                        v.toggle_disclosure(toggle_key.clone(), ix);
                    })
                    .child(
                        row()
                            .grow()
                            .min_w(0)
                            .items_center()
                            .gap(8)
                            .child(label(if expanded { "▾" } else { "▸" }, 10.5, FG_SUBTLE))
                            .child(badge("System", BG_CARD, FG_MUTED))
                            .child(label(preview, 11.5, FG_SUBTLE).truncate().grow().min_w(0)),
                    )
                    .child(label(ts, 10.5, FG_SUBTLE).shrink(0.0)),
            );
        if expanded && !trimmed.is_empty() {
            card = card.child(
                col()
                    .w_full()
                    .px(12)
                    .py(8)
                    .border_t(1, rgb(BORDER_HAIRLINE))
                    .child(mono_label(trimmed, 11.5, FG_MUTED)),
            );
        }
        card
    }

    fn render_standalone_thinking_card(&self, ix: usize, item: &TimelineItem) -> Node {
        let body = item
            .message
            .thinking
            .as_deref()
            .or(item.message.text.as_deref())
            .unwrap_or_default();
        self.render_thinking_disclosure(ix, format!("thinking-standalone:{}", item.key), body)
    }

    fn render_thinking_disclosure(&self, ix: usize, key: String, thinking: &str) -> Node {
        let expanded = self.expanded_keys.contains(&key);
        let trimmed = thinking.trim();
        let (line_count, first_line) = thinking_preview(trimmed);
        let toggle_key = key.clone();

        let mut card = col()
            .w_full()
            .rounded(6)
            .bg(rgb(BG_PANEL))
            .border(1, rgb(BORDER_HAIRLINE))
            .child(
                row()
                    .key(format!("toggle-{key}"))
                    .ax(Role::Button)
                    .label(&first_line)
                    .w_full()
                    .items_center()
                    .justify_between()
                    .gap(8)
                    .px(12)
                    .py(6)
                    .cursor(Cursor::Pointer)
                    .hover(|n| n.bg(rgb(BG_HOVER)))
                    .on_click(move |v: &mut Viewer, _, _| {
                        v.toggle_disclosure(toggle_key.clone(), ix);
                    })
                    .child(
                        row()
                            .grow()
                            .min_w(0)
                            .items_center()
                            .gap(8)
                            .child(label(if expanded { "▾" } else { "▸" }, 10.5, ACCENT))
                            .child(badge("Thinking", ACCENT_SOFT_BG, ACCENT))
                            .child(label(first_line, 11.5, FG_MUTED).truncate().grow().min_w(0)),
                    )
                    .child(label(format!("{line_count} lines"), 10.5, FG_SUBTLE).shrink(0.0)),
            );
        if expanded && !trimmed.is_empty() {
            card = card.child(
                col()
                    .w_full()
                    .px(12)
                    .py(8)
                    .border_t(1, rgb(BORDER_HAIRLINE))
                    .child(label(trimmed, 12.0, FG_MUTED)),
            );
        }
        card
    }

    fn render_skill_card(&self, ix: usize, item: &TimelineItem) -> Node {
        let key = format!("skill:{}", item.key);
        let expanded = self.expanded_keys.contains(&key);
        let (title_label, skill_md) = skill_label_and_md(item);
        let toggle_key = key.clone();

        let mut hdr = row()
            .key(format!("toggle-{key}"))
            .ax(Role::Button)
            .label(&title_label)
            .w_full()
            .items_center()
            .justify_between()
            .gap(8)
            .px(12)
            .py(8)
            .cursor(Cursor::Pointer)
            .hover(|n| n.bg(rgb(BG_HOVER)))
            .on_click(move |v: &mut Viewer, _, _| {
                v.toggle_disclosure(toggle_key.clone(), ix);
            })
            .child(
                row()
                    .grow()
                    .min_w(0)
                    .items_center()
                    .gap(8)
                    .child(label(if expanded { "▾" } else { "▸" }, 10.5, ACCENT))
                    .child(badge("Skill", ACCENT_SOFT_BG, ACCENT))
                    .child(
                        label(title_label, 12.0, FG_PRIMARY)
                            .medium()
                            .truncate()
                            .grow()
                            .min_w(0),
                    ),
            );
        if !skill_md.is_empty() {
            hdr = hdr.child(
                label(
                    if expanded {
                        "Hide SKILL.md"
                    } else {
                        "View SKILL.md"
                    },
                    10.5,
                    FG_SUBTLE,
                )
                .shrink(0.0),
            );
        }

        let mut card = col()
            .w_full()
            .rounded(6)
            .bg(rgb(BG_CARD))
            .border(1, rgb(BORDER_HAIRLINE))
            .child(hdr);
        if expanded && !skill_md.is_empty() {
            card = card.child(
                col()
                    .w_full()
                    .px(12)
                    .py(10)
                    .border_t(1, rgb(BORDER_HAIRLINE))
                    .bg(rgb(BG_PANEL))
                    .child(render_markdown_blocks(skill_md)),
            );
        }
        card
    }

    fn render_workflow_item_card(&self, item: &TimelineItem, call_index: usize) -> Node {
        match workflow_for_item(item, call_index) {
            Some(wf) => render_workflow_detail_card(wf),
            None => col()
                .w_full()
                .p(12)
                .rounded(6)
                .bg(rgb(BG_CARD))
                .border(1, rgb(BORDER_HAIRLINE))
                .child(label("Workflow execution record", 12.0, FG_MUTED)),
        }
    }

    fn render_workflow_tools_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        excluded_call_index: usize,
    ) -> Node {
        let calls: Vec<(usize, &AssembledToolCall)> = item
            .message
            .tool_calls
            .iter()
            .enumerate()
            .filter(|(i, _)| *i != excluded_call_index)
            .collect();
        col()
            .w_full()
            .gap(6)
            .p(12)
            .rounded(6)
            .bg(rgb(BG_CARD))
            .border(1, rgb(BORDER_HAIRLINE))
            .children(
                calls.into_iter().map(|(call_ix, call)| {
                    self.render_tool_call_card(ix, &item.key, call_ix, call)
                }),
            )
    }

    fn render_message_card(&self, ix: usize, item: &TimelineItem, is_highlighted: bool) -> Node {
        let msg: &AssembledMessage = &item.message;
        let is_prompt = msg.msg_type.as_deref() == Some("user");
        let role_title = if is_prompt { "Prompt" } else { "Assistant" };
        let ts = format_timestamp_short(msg.timestamp.as_deref());
        let token_badge = match (msg.input_tokens, msg.output_tokens) {
            (Some(i), Some(o)) if i + o > 0 => Some(format!(
                "{} in / {} out",
                format_tokens(i),
                format_tokens(o)
            )),
            (Some(i), None) if i > 0 => Some(format!("{} in", format_tokens(i))),
            (None, Some(o)) if o > 0 => Some(format!("{} out", format_tokens(o))),
            _ => None,
        };
        let duration_badge = msg
            .turn_duration_ms
            .filter(|d| *d > 0)
            .map(format_duration_ms);
        let model_badge = msg.model.as_deref().filter(|m| !m.is_empty());
        let body_text = msg.text.as_deref().map(str::trim).filter(|t| !t.is_empty());

        let mut left_meta = row().grow().min_w(0).items_center().gap(8).child(
            label(
                role_title,
                12.0,
                if is_prompt { ACCENT } else { FG_PRIMARY },
            )
            .bold()
            .shrink(0.0),
        );
        if let Some(model) = model_badge {
            left_meta = left_meta.child(
                row()
                    .shrink(0.0)
                    .max_w(180)
                    .px(6)
                    .py(1)
                    .rounded(4)
                    .items_center()
                    .bg(rgb(BG_PANEL))
                    .child(mono_label(model, 10.0, FG_MUTED).truncate().min_w(0)),
            );
        }
        if is_highlighted {
            left_meta = left_meta.child(badge("Matched Evidence", ACCENT_SOFT_BG, ACCENT));
        }

        let mut right_meta = row().shrink(0.0).items_center().gap(8);
        if let Some(tok) = token_badge {
            right_meta = right_meta.child(label(tok, 10.5, FG_SUBTLE));
        }
        if let Some(dur) = duration_badge {
            right_meta = right_meta.child(label(format!("· {dur}"), 10.5, FG_SUBTLE));
        }
        right_meta = right_meta.child(label(ts, 10.5, FG_SUBTLE));

        let mut inner = col().grow().min_w(0).p(14).gap(10).child(
            row()
                .w_full()
                .items_center()
                .justify_between()
                .gap(8)
                .child(left_meta)
                .child(right_meta),
        );
        if let Some(thinking) = msg.thinking.as_deref().filter(|t| !t.trim().is_empty()) {
            inner = inner.child(self.render_thinking_disclosure(
                ix,
                format!("msg-think:{}", item.key),
                thinking,
            ));
        }
        if let Some(text_body) = body_text {
            inner = inner.child(render_markdown_blocks(text_body));
        }
        if !msg.tool_calls.is_empty() {
            inner = inner.child(col().w_full().gap(6).children(
                msg.tool_calls.iter().enumerate().map(|(call_ix, call)| {
                    self.render_tool_call_card(ix, &item.key, call_ix, call)
                }),
            ));
        }

        let mut card = row()
            .w_full()
            .items_stretch()
            .rounded(6)
            .clip()
            .bg(rgb(if is_prompt { BG_SELECTED } else { BG_CARD }))
            .border(
                1,
                rgb(if is_highlighted {
                    ACCENT
                } else {
                    BORDER_HAIRLINE
                }),
            );
        if is_prompt {
            card = card.child(col().w(3.5).shrink(0.0).bg(rgb(ACCENT)));
        }
        card.child(inner)
    }

    fn render_tool_call_card(
        &self,
        item_ix: usize,
        item_key: &str,
        call_ix: usize,
        call: &AssembledToolCall,
    ) -> Node {
        let key = tool_call_key(item_key, call_ix, call);
        let expanded = self.expanded_keys.contains(&key);
        let is_error = call.result.as_ref().is_some_and(|r| r.is_error);
        let toggle_key = key.clone();
        let full_lines_key = format!("{key}:all-lines");
        let show_all_lines = self.expanded_keys.contains(&full_lines_key);

        let mut hdr_left = row()
            .grow()
            .min_w(0)
            .items_center()
            .gap(8)
            .child(label(if expanded { "▾" } else { "▸" }, 10.5, FG_MUTED))
            .child(
                row()
                    .shrink(0.0)
                    .px(6)
                    .py(2)
                    .rounded(4)
                    .items_center()
                    .bg(rgb(BG_CARD))
                    .child(mono_label(&call.name, 11.0, FG_PRIMARY).bold()),
            );
        if !call.arg_preview.is_empty() {
            hdr_left = hdr_left.child(
                mono_label(&call.arg_preview, 11.0, FG_MUTED)
                    .truncate()
                    .grow()
                    .min_w(0),
            );
        }

        let mut toggle_hdr = row()
            .key(format!("hdr-{key}"))
            .ax(Role::Button)
            .label(format!("{} {}", call.name, call.arg_preview))
            .grow()
            .min_w(0)
            .items_center()
            .justify_between()
            .gap(8)
            .px(10)
            .py(6)
            .cursor(Cursor::Pointer)
            .hover(|n| n.bg(rgb(BG_HOVER)))
            .on_click(move |v: &mut Viewer, _, _| {
                v.toggle_disclosure(toggle_key.clone(), item_ix);
            })
            .child(hdr_left);
        if is_error {
            toggle_hdr = toggle_hdr.child(badge("error", DIFF_DEL_BG, DIFF_DEL_FG));
        }

        let mut header_row = row()
            .w_full()
            .items_center()
            .bg(rgb(BG_PANEL))
            .child(toggle_hdr);
        if let Some(sub) = call.subagent.clone() {
            let sub_type = sub
                .agent_type
                .as_deref()
                .filter(|t| !t.is_empty())
                .unwrap_or("agent")
                .to_owned();
            header_row = header_row.child(
                row().shrink(0.0).pr(8).py(3).items_center().child(
                    action_button(
                        &format!("sub-drill-{key}"),
                        &format!("Subagent: {sub_type} →"),
                        true,
                    )
                    .on_click(move |v: &mut Viewer, _, _| {
                        v.drill_into_subagent(&sub);
                    }),
                ),
            );
        }

        let mut card = col()
            .w_full()
            .rounded(6)
            .clip()
            .bg(rgb(BG_PANEL))
            .border(
                1,
                rgb(if is_error {
                    DIFF_DEL_FG
                } else {
                    BORDER_HAIRLINE
                }),
            )
            .child(header_row);
        if expanded {
            let formatted = format_tool_body(call);
            card = card.child(
                col()
                    .w_full()
                    .border_t(1, rgb(BORDER_HAIRLINE))
                    .bg(rgb(BG_CODE))
                    .child(render_formatted_tool_body(
                        item_ix,
                        full_lines_key,
                        show_all_lines,
                        formatted,
                    )),
            );
        }
        card
    }
}

fn render_summary_card(sum: &SummaryDetail) -> Node {
    let ts = format_timestamp_short(sum.timestamp.as_deref());
    let tok_label = match (sum.input_tokens, sum.output_tokens) {
        (Some(i), Some(o)) => Some(format!("in {i} / out {o}")),
        (Some(i), None) => Some(format!("in {i}")),
        (None, Some(o)) => Some(format!("out {o}")),
        (None, None) => None,
    };
    let mut meta = row()
        .w_full()
        .items_center()
        .justify_between()
        .child(label(ts, 10.5, FG_SUBTLE));
    if let Some(tok) = tok_label {
        meta = meta.child(label(tok, 10.5, FG_SUBTLE));
    }
    col()
        .w_full()
        .gap(6)
        .p(10)
        .rounded(6)
        .bg(rgb(BG_APP))
        .border(1, rgb(BORDER_HAIRLINE))
        .child(meta)
        .child(render_markdown_blocks(&sum.content))
}

fn render_workflow_detail_card(wf: &WorkflowDetail) -> Node {
    let name = wf
        .workflow_name
        .as_deref()
        .filter(|n| !n.is_empty())
        .unwrap_or("Workflow Run");
    let status = wf
        .status
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or("completed");
    let phases = group_workflow_phases(wf);

    let mut right = row()
        .shrink(0.0)
        .items_center()
        .gap(8)
        .child(badge(status, BG_APP, FG_PRIMARY));
    if let Some(ms) = wf.duration_ms {
        right = right.child(label(format_duration_ms(ms), 11.0, FG_MUTED));
    }
    if let Some(tok) = wf.total_tokens {
        right = right.child(label(format_tokens(tok), 11.0, FG_MUTED));
    }

    let mut card = col()
        .w_full()
        .gap(8)
        .p(12)
        .rounded(6)
        .bg(rgb(BG_CARD))
        .border(1, rgb(ACCENT_DEEP))
        .child(
            row()
                .w_full()
                .items_center()
                .justify_between()
                .gap(8)
                .child(
                    row()
                        .grow()
                        .min_w(0)
                        .items_center()
                        .gap(8)
                        .child(badge("Workflow", ACCENT_SOFT_BG, ACCENT))
                        .child(
                            label(name, 12.5, FG_PRIMARY)
                                .bold()
                                .truncate()
                                .grow()
                                .min_w(0),
                        ),
                )
                .child(right),
        );

    if !phases.is_empty() {
        card = card.child(col().w_full().gap(6).children(phases.into_iter().map(
            |(phase_name, agents)| {
                col()
                    .w_full()
                    .rounded(4)
                    .bg(rgb(BG_PANEL))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        row()
                            .w_full()
                            .px(10)
                            .py(4)
                            .border_b(1, rgb(BORDER_HAIRLINE))
                            .child(label(format!("Phase: {phase_name}"), 10.5, FG_MUTED).bold()),
                    )
                    .children(agents.into_iter().map(|ag| {
                        let agent_label = ag
                            .label
                            .as_deref()
                            .filter(|l| !l.is_empty())
                            .unwrap_or(&ag.agent_id);
                        let state = ag.state.as_deref().unwrap_or("done");
                        let metrics = match (ag.duration_ms, ag.tokens) {
                            (Some(d), Some(t)) => {
                                format!("{} · {}", format_duration_ms(d), format_tokens(t))
                            }
                            (Some(d), None) => format_duration_ms(d),
                            (None, Some(t)) => format_tokens(t),
                            (None, None) => String::new(),
                        };
                        let mut ag_right = row().shrink(0.0).items_center().gap(8);
                        if !metrics.is_empty() {
                            ag_right = ag_right.child(label(metrics, 11.0, FG_SUBTLE));
                        }
                        ag_right = ag_right.child(label(state, 11.0, FG_SUBTLE));
                        row()
                            .w_full()
                            .items_center()
                            .justify_between()
                            .gap(8)
                            .px(10)
                            .py(4)
                            .child(
                                mono_label(agent_label, 11.0, FG_PRIMARY)
                                    .truncate()
                                    .grow()
                                    .min_w(0),
                            )
                            .child(ag_right)
                    }))
            },
        )));
    }
    card
}

fn render_formatted_tool_body(
    item_ix: usize,
    full_lines_key: String,
    show_all_lines: bool,
    body: FormattedToolBody,
) -> Node {
    match body {
        FormattedToolBody::Diff {
            diff,
            output_chip,
            is_error,
        } => render_diff_tool_body(
            item_ix,
            full_lines_key,
            show_all_lines,
            diff,
            output_chip,
            is_error,
        ),
        FormattedToolBody::Terminal {
            command,
            description,
            output,
            is_error,
        } => render_terminal_tool_body(
            item_ix,
            full_lines_key,
            show_all_lines,
            command,
            description,
            output,
            is_error,
        ),
        FormattedToolBody::CodeAct {
            source,
            status,
            cell_id,
            blocks,
            truncated,
        } => render_code_act_tool_body(source, status, cell_id, blocks, truncated),
        FormattedToolBody::FileContent {
            label: content_label,
            path,
            lines,
            output_chip,
            is_error,
        } => render_file_content_tool_body(
            item_ix,
            full_lines_key,
            show_all_lines,
            content_label,
            path,
            lines,
            output_chip,
            is_error,
        ),
        FormattedToolBody::Structured {
            arg_fields,
            pretty_input,
            pretty_output,
            is_error,
        } => render_structured_tool_body(
            item_ix,
            full_lines_key,
            show_all_lines,
            arg_fields,
            pretty_input,
            pretty_output,
            is_error,
        ),
    }
}

fn render_diff_tool_body(
    item_ix: usize,
    full_lines_key: String,
    show_all: bool,
    diff: DiffBlock,
    output_chip: Option<String>,
    is_error: bool,
) -> Node {
    let total_lines = diff.lines.len();
    let visible_count = if show_all {
        total_lines
    } else {
        total_lines.min(COLLAPSED_DIFF_LIMIT)
    };

    let mut hdr_left = row().grow().min_w(0).items_center().gap(8);
    if let Some(p) = diff.file_path {
        hdr_left = hdr_left.child(mono_label(p, 11.0, FG_PRIMARY).truncate().min_w(0));
    }
    hdr_left = hdr_left
        .child(
            mono_label(format!("+{}", diff.additions), 11.0, DIFF_ADD_FG)
                .bold()
                .shrink(0.0),
        )
        .child(
            mono_label(format!("-{}", diff.deletions), 11.0, DIFF_DEL_FG)
                .bold()
                .shrink(0.0),
        );

    let mut hdr = row()
        .w_full()
        .items_center()
        .justify_between()
        .gap(8)
        .px(12)
        .py(6)
        .bg(rgb(BG_PANEL))
        .border_b(1, rgb(BORDER_HAIRLINE))
        .child(hdr_left);
    if let Some(chip) = output_chip {
        hdr = hdr
            .child(label(chip, 10.5, if is_error { DIFF_DEL_FG } else { FG_SUBTLE }).shrink(0.0));
    }

    let mut out =
        col()
            .w_full()
            .child(hdr)
            .children(diff.lines.into_iter().take(visible_count).map(|line| {
                let (row_bg, fg, prefix) = match line.kind {
                    DiffLineKind::Add => (DIFF_ADD_BG, DIFF_ADD_FG, "+"),
                    DiffLineKind::Del => (DIFF_DEL_BG, DIFF_DEL_FG, "-"),
                    DiffLineKind::Context => (BG_CODE, FG_MUTED, " "),
                };
                let old_s = line
                    .old_no
                    .map(|n| format!("{n:>4}"))
                    .unwrap_or_else(|| "    ".to_owned());
                let new_s = line
                    .new_no
                    .map(|n| format!("{n:>4}"))
                    .unwrap_or_else(|| "    ".to_owned());
                row()
                    .w_full()
                    .min_h(16)
                    .items_start()
                    .px(10)
                    .py(1)
                    .bg(rgb(row_bg))
                    .child(
                        mono_label(format!("{old_s} {new_s}"), 11.5, FG_SUBTLE)
                            .w(74)
                            .shrink(0.0),
                    )
                    .child(mono_label(prefix, 11.5, fg).w(14).shrink(0.0))
                    .child(mono_label(line.text, 11.5, fg).grow().min_w(0))
            }));
    if total_lines > COLLAPSED_DIFF_LIMIT {
        out = out.child(render_show_all_lines_button(
            item_ix,
            full_lines_key,
            show_all,
            total_lines,
        ));
    }
    out
}

fn render_terminal_tool_body(
    item_ix: usize,
    full_lines_key: String,
    show_all: bool,
    command: String,
    description: Option<String>,
    output: String,
    is_error: bool,
) -> Node {
    let lines: Vec<&str> = output.lines().collect();
    let total = lines.len();
    let shown_text = if show_all || total <= COLLAPSED_LINE_LIMIT {
        output
    } else {
        lines[..COLLAPSED_LINE_LIMIT].join("\n")
    };

    let mut out = col().w_full();
    if let Some(desc) = description.filter(|d| !d.is_empty()) {
        out = out.child(
            col()
                .w_full()
                .px(12)
                .pt(8)
                .child(label(desc, 11.0, FG_SUBTLE)),
        );
    }
    out = out.child(
        col()
            .w_full()
            .px(12)
            .py(8)
            .border_b(1, rgb(BORDER_HAIRLINE))
            .child(mono_label(format!("$ {command}"), 11.5, ACCENT)),
    );
    if !shown_text.is_empty() {
        out = out.child(col().w_full().px(12).py(8).child(mono_label(
            shown_text,
            11.5,
            if is_error { DIFF_DEL_FG } else { FG_PRIMARY },
        )));
    }
    if total > COLLAPSED_LINE_LIMIT {
        out = out.child(render_show_all_lines_button(
            item_ix,
            full_lines_key,
            show_all,
            total,
        ));
    }
    out
}

fn render_code_act_tool_body(
    source: String,
    status: String,
    cell_id: Option<String>,
    blocks: Vec<String>,
    truncated: bool,
) -> Node {
    let numbered_js: String = source
        .lines()
        .enumerate()
        .map(|(i, l)| format!("{:>3} │ {l}", i + 1))
        .collect::<Vec<_>>()
        .join("\n");

    let mut hdr_left = row()
        .grow()
        .min_w(0)
        .items_center()
        .gap(8)
        .child(label("CodeAct JS", 10.5, ACCENT).bold().shrink(0.0));
    if let Some(cid) = cell_id {
        hdr_left = hdr_left.child(
            mono_label(format!("cell:{cid}"), 10.5, FG_SUBTLE)
                .truncate()
                .grow()
                .min_w(0),
        );
    }

    let mut hdr_right = row().shrink(0.0).items_center().gap(8);
    if truncated {
        hdr_right = hdr_right.child(badge("truncated", WARNING_BG, WARNING_FG));
    }
    hdr_right = hdr_right.child(label(status, 10.5, FG_MUTED));

    let mut out = col().w_full().child(
        row()
            .w_full()
            .items_center()
            .justify_between()
            .gap(8)
            .px(12)
            .py(6)
            .bg(rgb(BG_PANEL))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .child(hdr_left)
            .child(hdr_right),
    );
    if !numbered_js.is_empty() {
        out = out.child(col().w_full().px(12).py(8).child(mono_label(
            numbered_js,
            11.5,
            FG_PRIMARY,
        )));
    }
    out.children(blocks.into_iter().map(|blk| {
        col()
            .w_full()
            .px(12)
            .py(8)
            .border_t(1, rgb(BORDER_HAIRLINE))
            .bg(rgb(BG_APP))
            .child(mono_label(blk, 11.0, FG_MUTED))
    }))
}

#[allow(clippy::too_many_arguments)]
fn render_file_content_tool_body(
    item_ix: usize,
    full_lines_key: String,
    show_all: bool,
    content_label: String,
    path: Option<String>,
    lines: Vec<(String, String)>,
    output_chip: Option<String>,
    is_error: bool,
) -> Node {
    let total = lines.len();
    let visible = if show_all {
        total
    } else {
        total.min(COLLAPSED_LINE_LIMIT)
    };
    let rendered_lines: String = lines
        .into_iter()
        .take(visible)
        .map(|(no, txt)| format!("{no:>4} │ {txt}"))
        .collect::<Vec<_>>()
        .join("\n");

    let mut hdr_left = row()
        .grow()
        .min_w(0)
        .items_center()
        .gap(8)
        .child(label(content_label, 11.0, ACCENT).shrink(0.0));
    if let Some(p) = path {
        hdr_left = hdr_left.child(mono_label(p, 11.0, FG_PRIMARY).truncate().grow().min_w(0));
    }

    let mut hdr = row()
        .w_full()
        .items_center()
        .justify_between()
        .gap(8)
        .px(12)
        .py(6)
        .bg(rgb(BG_PANEL))
        .border_b(1, rgb(BORDER_HAIRLINE))
        .child(hdr_left);
    if let Some(chip) = output_chip {
        hdr = hdr.child(label(chip, 11.0, FG_SUBTLE).shrink(0.0));
    }

    let mut out = col().w_full().child(hdr);
    if !rendered_lines.is_empty() {
        out = out.child(col().w_full().px(12).py(8).child(mono_label(
            rendered_lines,
            11.5,
            if is_error { DIFF_DEL_FG } else { FG_PRIMARY },
        )));
    }
    if total > COLLAPSED_LINE_LIMIT {
        out = out.child(render_show_all_lines_button(
            item_ix,
            full_lines_key,
            show_all,
            total,
        ));
    }
    out
}

fn render_structured_tool_body(
    item_ix: usize,
    full_lines_key: String,
    show_all: bool,
    arg_fields: Vec<(String, String)>,
    pretty_input: String,
    pretty_output: Option<String>,
    is_error: bool,
) -> Node {
    let out_str = pretty_output.unwrap_or_default();
    let out_lines: Vec<&str> = out_str.lines().collect();
    let total_out_lines = out_lines.len();
    let shown_out = if show_all || total_out_lines <= COLLAPSED_LINE_LIMIT {
        out_str
    } else {
        out_lines[..COLLAPSED_LINE_LIMIT].join("\n")
    };

    let mut out = col().w_full();
    if !arg_fields.is_empty() {
        out = out.child(
            col()
                .w_full()
                .gap(4)
                .px(12)
                .py(8)
                .children(arg_fields.into_iter().map(|(k, v)| {
                    row()
                        .w_full()
                        .items_start()
                        .gap(8)
                        .child(mono_label(k, 11.0, FG_SUBTLE).w(110).shrink(0.0))
                        .child(mono_label(v, 11.0, FG_PRIMARY).grow().min_w(0))
                })),
        );
    } else if !pretty_input.trim().is_empty() {
        out = out.child(col().w_full().px(12).py(8).child(mono_label(
            pretty_input,
            11.0,
            FG_PRIMARY,
        )));
    }
    if !shown_out.trim().is_empty() {
        out = out.child(
            col()
                .w_full()
                .px(12)
                .py(8)
                .border_t(1, rgb(BORDER_HAIRLINE))
                .bg(rgb(BG_APP))
                .child(mono_label(
                    shown_out,
                    11.0,
                    if is_error { DIFF_DEL_FG } else { FG_MUTED },
                )),
        );
    }
    if total_out_lines > COLLAPSED_LINE_LIMIT {
        out = out.child(render_show_all_lines_button(
            item_ix,
            full_lines_key,
            show_all,
            total_out_lines,
        ));
    }
    out
}

fn render_show_all_lines_button(
    item_ix: usize,
    full_lines_key: String,
    show_all: bool,
    total_lines: usize,
) -> Node {
    let btn_text = if show_all {
        format!("Collapse output ({total_lines} lines)")
    } else {
        format!("Show all {total_lines} lines")
    };
    let toggle_key = full_lines_key.clone();
    row()
        .key(format!("lines-btn-{full_lines_key}"))
        .ax(Role::Button)
        .label(&btn_text)
        .w_full()
        .px(12)
        .py(6)
        .items_center()
        .cursor(Cursor::Pointer)
        .bg(rgb(BG_PANEL))
        .hover(|n| n.bg(rgb(BG_HOVER)))
        .border_t(1, rgb(BORDER_HAIRLINE))
        .on_click(move |v: &mut Viewer, _, _| {
            v.toggle_disclosure(toggle_key.clone(), item_ix);
        })
        .child(label(btn_text, 11.0, ACCENT).medium())
}
