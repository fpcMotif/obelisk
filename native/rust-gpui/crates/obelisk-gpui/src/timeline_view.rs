// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::BTreeMap;
use std::path::PathBuf;

use gpui::{
    AnyElement, Context, Div, ElementId, FontWeight, MouseButton, SharedString, div, list,
    prelude::*, px, rgb,
};
use obelisk_store::{
    AssembledMessage, AssembledToolCall, DiffBlock, DiffLineKind, FormattedToolBody,
    SessionSummary, SummaryDetail, TimelineItem, TimelineItemKind, WorkflowAgentDetail,
    WorkflowDetail, format_tool_body,
};

use crate::app_view::AppView;
use crate::theme::{
    ACCENT, ACCENT_DEEP, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_HOVER, BG_PANEL,
    BG_SELECTED, BORDER_HAIRLINE, DIFF_ADD_BG, DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED,
    FG_PRIMARY, FG_SUBTLE, WARNING_BG, WARNING_FG, format_duration_ms, format_timestamp_short,
    format_tokens, mono_font_family,
};

const COLLAPSED_LINE_LIMIT: usize = 24;
const COLLAPSED_DIFF_LIMIT: usize = 60;

#[derive(Debug, PartialEq, Eq)]
pub enum MarkdownBlock {
    Heading { level: u8, text: String },
    Code { lang: Option<String>, code: String },
    ListItem { marker: String, text: String },
    Quote(String),
    Rule,
    Paragraph(String),
}

pub fn parse_markdown_blocks(raw: &str) -> Vec<MarkdownBlock> {
    let mut blocks = Vec::new();
    let mut paragraph_buf = Vec::new();
    let mut in_code = false;
    let mut code_lang: Option<String> = None;
    let mut code_lines = Vec::new();

    let flush_paragraph = |buf: &mut Vec<String>, out: &mut Vec<MarkdownBlock>| {
        if !buf.is_empty() {
            out.push(MarkdownBlock::Paragraph(buf.join("\n")));
            buf.clear();
        }
    };

    for line in raw.lines() {
        let trimmed_start = line.trim_start();
        if let Some(fence_rest) = trimmed_start.strip_prefix("```") {
            if in_code {
                blocks.push(MarkdownBlock::Code {
                    lang: code_lang.take(),
                    code: code_lines.join("\n"),
                });
                code_lines.clear();
                in_code = false;
            } else {
                flush_paragraph(&mut paragraph_buf, &mut blocks);
                let lang = fence_rest.trim();
                code_lang = (!lang.is_empty()).then(|| lang.to_string());
                in_code = true;
            }
            continue;
        }

        if in_code {
            code_lines.push(line.to_string());
            continue;
        }

        let trimmed = line.trim();
        if trimmed.is_empty() {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            continue;
        }

        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Rule);
            continue;
        }

        if let Some(h) = trimmed.strip_prefix("#### ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 4,
                text: h.to_string(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("### ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 3,
                text: h.to_string(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("## ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 2,
                text: h.to_string(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("# ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 1,
                text: h.to_string(),
            });
            continue;
        }

        if let Some(q) = trimmed.strip_prefix("> ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Quote(q.to_string()));
            continue;
        }

        if let Some(item) = trimmed
            .strip_prefix("- ")
            .or_else(|| trimmed.strip_prefix("* "))
        {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::ListItem {
                marker: "•".to_string(),
                text: item.to_string(),
            });
            continue;
        }

        if let Some((num, rest)) = trimmed.split_once(". ")
            && !num.is_empty()
            && num.bytes().all(|b| b.is_ascii_digit())
        {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::ListItem {
                marker: format!("{num}."),
                text: rest.to_string(),
            });
            continue;
        }

        paragraph_buf.push(line.to_string());
    }

    if in_code {
        blocks.push(MarkdownBlock::Code {
            lang: code_lang,
            code: code_lines.join("\n"),
        });
    }
    flush_paragraph(&mut paragraph_buf, &mut blocks);
    blocks
}

pub fn render_markdown_blocks(raw: &str) -> Div {
    let mono = mono_font_family();
    let blocks = parse_markdown_blocks(raw);

    div()
        .flex()
        .flex_col()
        .gap_2()
        .w_full()
        .children(blocks.into_iter().map(|block| match block {
            MarkdownBlock::Heading { level, text } => {
                let sz = match level {
                    1 => px(15.5),
                    2 => px(14.),
                    3 => px(13.),
                    _ => px(12.5),
                };
                div()
                    .pt_1()
                    .text_size(sz)
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(rgb(FG_PRIMARY))
                    .child(text)
                    .into_any_element()
            }
            MarkdownBlock::Code { lang, code } => div()
                .flex()
                .flex_col()
                .w_full()
                .rounded_md()
                .bg(rgb(BG_CODE))
                .border_1()
                .border_color(rgb(BORDER_HAIRLINE))
                .when_some(lang, |el, l| {
                    el.child(
                        div()
                            .px_2p5()
                            .py_1()
                            .border_b_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .text_size(px(10.5))
                            .font_family(mono)
                            .text_color(rgb(FG_SUBTLE))
                            .child(l),
                    )
                })
                .child(
                    div()
                        .p_2p5()
                        .font_family(mono)
                        .text_size(px(11.5))
                        .line_height(px(17.))
                        .text_color(rgb(FG_PRIMARY))
                        .child(code),
                )
                .into_any_element(),
            MarkdownBlock::ListItem { marker, text } => div()
                .flex()
                .flex_row()
                .items_start()
                .gap_2()
                .pl_1()
                .child(
                    div()
                        .flex_shrink_0()
                        .text_size(px(12.))
                        .text_color(rgb(ACCENT))
                        .child(marker),
                )
                .child(
                    div()
                        .flex_1()
                        .text_size(px(12.5))
                        .line_height(px(18.5))
                        .text_color(rgb(FG_PRIMARY))
                        .child(text),
                )
                .into_any_element(),
            MarkdownBlock::Quote(q) => div()
                .pl_2p5()
                .py_0p5()
                .border_l_2()
                .border_color(rgb(ACCENT_DEEP))
                .text_size(px(12.))
                .line_height(px(18.))
                .text_color(rgb(FG_MUTED))
                .child(q)
                .into_any_element(),
            MarkdownBlock::Rule => div()
                .w_full()
                .h(px(1.))
                .my_1()
                .bg(rgb(BORDER_HAIRLINE))
                .into_any_element(),
            MarkdownBlock::Paragraph(p) => div()
                .text_size(px(12.5))
                .line_height(px(19.))
                .text_color(rgb(FG_PRIMARY))
                .child(p)
                .into_any_element(),
        }))
}

impl AppView {
    pub fn render_timeline_pane(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let Some(snapshot) = self.active_session.clone() else {
            return div()
                .flex()
                .flex_col()
                .flex_1()
                .h_full()
                .items_center()
                .justify_center()
                .gap_2()
                .bg(rgb(BG_APP))
                .child(
                    div()
                        .text_size(px(13.5))
                        .font_weight(FontWeight::MEDIUM)
                        .text_color(rgb(FG_MUTED))
                        .child("Select a session to audit its canonical transcript"),
                )
                .child(
                    div()
                        .text_size(px(11.5))
                        .text_color(rgb(FG_SUBTLE))
                        .child("All providers project through ADR 0007 TimelineItem records"),
                )
                .into_any_element();
        };

        let in_subagent = !self.subagent_stack.is_empty();
        let active_list_state = if let Some(sub) = self.subagent_stack.last() {
            sub.list_state.clone()
        } else {
            self.timeline_list_state.clone()
        };
        let visible_item_count = if let Some(sub) = self.subagent_stack.last() {
            sub.items.len()
        } else {
            snapshot.items.len()
        };

        div()
            .flex()
            .flex_col()
            .flex_1()
            .h_full()
            .overflow_hidden()
            .bg(rgb(BG_APP))
            .child(self.render_session_header(&snapshot.session, &snapshot.summaries, cx))
            .when(in_subagent, |el| {
                el.child(self.render_subagent_drilldown_banner(&snapshot.session, cx))
            })
            .child(
                div()
                    .flex_1()
                    .overflow_hidden()
                    .child(if visible_item_count == 0 {
                        div()
                            .flex()
                            .items_center()
                            .justify_center()
                            .size_full()
                            .text_size(px(12.))
                            .text_color(rgb(FG_SUBTLE))
                            .child("No visible timeline evidence items in this scope.")
                            .into_any_element()
                    } else {
                        list(
                            active_list_state,
                            cx.processor(|this, ix, _window, cx| {
                                this.render_virtual_timeline_row(ix, cx)
                            }),
                        )
                        .size_full()
                        .into_any_element()
                    }),
            )
            .into_any_element()
    }

    fn render_session_header(
        &self,
        session_opt: &Option<SessionSummary>,
        summaries: &[SummaryDetail],
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let title = session_opt
            .as_ref()
            .and_then(|s| s.title.as_deref())
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .unwrap_or("Untitled session")
            .to_string();
        let source = session_opt
            .as_ref()
            .map(|s| s.source.clone())
            .unwrap_or_else(|| "unknown".to_string());
        let project = session_opt.as_ref().and_then(|s| s.project.clone());
        let branch = session_opt.as_ref().and_then(|s| s.git_branch.clone());
        let started = format_timestamp_short(
            session_opt.as_ref().and_then(|s| s.started_at.as_deref()),
        );
        let ended =
            format_timestamp_short(session_opt.as_ref().and_then(|s| s.ended_at.as_deref()));
        let msg_count = session_opt.as_ref().map(|s| s.message_count).unwrap_or(0);
        let jsonl_path = session_opt
            .as_ref()
            .and_then(|s| s.jsonl_path.as_ref())
            .filter(|p| !p.is_empty())
            .map(PathBuf::from);
        let summaries_expanded = self.summaries_expanded;
        let summaries_owned: Vec<SummaryDetail> = summaries.to_vec();

        div()
            .flex()
            .flex_col()
            .gap_2()
            .px_4()
            .py_3()
            .bg(rgb(BG_PANEL))
            .border_b_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_3()
                    .child(
                        div()
                            .flex_1()
                            .truncate()
                            .text_size(px(15.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(FG_PRIMARY))
                            .child(title),
                    )
                    .when_some(jsonl_path, |el, path| {
                        el.child(
                            div()
                                .id("reveal-transcript-btn")
                                .flex_shrink_0()
                                .px_2p5()
                                .py_1()
                                .rounded_md()
                                .cursor_pointer()
                                .bg(rgb(BG_CARD))
                                .border_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .hover(|s| s.bg(rgb(BG_HOVER)))
                                .text_size(px(11.))
                                .text_color(rgb(FG_PRIMARY))
                                .on_click(cx.listener(move |this, _, _, cx| {
                                    this.reveal_filesystem_path(path.clone(), cx);
                                }))
                                .child("Reveal Transcript"),
                        )
                    }),
            )
            .child(
                div()
                    .flex()
                    .flex_row()
                    .flex_wrap()
                    .items_center()
                    .gap_2()
                    .child(
                        div()
                            .px_2()
                            .py(px(1.5))
                            .rounded_sm()
                            .bg(rgb(ACCENT_SOFT_BG))
                            .text_size(px(10.5))
                            .font_weight(FontWeight::MEDIUM)
                            .text_color(rgb(ACCENT))
                            .child(source),
                    )
                    .when_some(project, |el, p| {
                        el.child(
                            div()
                                .px_2()
                                .py(px(1.5))
                                .rounded_sm()
                                .bg(rgb(BG_CARD))
                                .text_size(px(10.5))
                                .text_color(rgb(FG_PRIMARY))
                                .child(p),
                        )
                    })
                    .when_some(branch.filter(|b| !b.is_empty()), |el, b| {
                        el.child(
                            div()
                                .px_2()
                                .py(px(1.5))
                                .rounded_sm()
                                .bg(rgb(BG_CARD))
                                .font_family(mono_font_family())
                                .text_size(px(10.5))
                                .text_color(rgb(FG_MUTED))
                                .child(format!("⎇ {b}")),
                        )
                    })
                    .child(
                        div()
                            .text_size(px(11.))
                            .text_color(rgb(FG_SUBTLE))
                            .child(format!("{started} → {ended}")),
                    )
                    .child(
                        div()
                            .text_size(px(11.))
                            .text_color(rgb(FG_MUTED))
                            .child(format!("· {msg_count} messages")),
                    ),
            )
            .when(!summaries_owned.is_empty(), |el| {
                let summary_count = summaries_owned.len();
                el.child(
                    div()
                        .flex()
                        .flex_col()
                        .rounded_md()
                        .bg(rgb(BG_CARD))
                        .border_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .child(
                            div()
                                .id("toggle-session-summaries")
                                .flex()
                                .flex_row()
                                .items_center()
                                .justify_between()
                                .px_3()
                                .py_1p5()
                                .cursor_pointer()
                                .hover(|s| s.bg(rgb(BG_HOVER)))
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.summaries_expanded = !this.summaries_expanded;
                                    cx.notify();
                                }))
                                .child(
                                    div()
                                        .flex()
                                        .flex_row()
                                        .items_center()
                                        .gap_1p5()
                                        .child(
                                            div()
                                                .text_size(px(10.5))
                                                .text_color(rgb(ACCENT))
                                                .child(if summaries_expanded { "▾" } else { "▸" }),
                                        )
                                        .child(
                                            div()
                                                .text_size(px(11.5))
                                                .font_weight(FontWeight::MEDIUM)
                                                .text_color(rgb(FG_PRIMARY))
                                                .child(format!(
                                                    "Compaction / Session Summaries ({summary_count})"
                                                )),
                                        ),
                                ),
                        )
                        .when(summaries_expanded, |card| {
                            card.child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_2()
                                    .px_3()
                                    .pb_2p5()
                                    .pt_1()
                                    .border_t_1()
                                    .border_color(rgb(BORDER_HAIRLINE))
                                    .children(summaries_owned.into_iter().map(|sum| {
                                        let ts = format_timestamp_short(sum.timestamp.as_deref());
                                        let tok_label = match (sum.input_tokens, sum.output_tokens)
                                        {
                                            (Some(i), Some(o)) => {
                                                Some(format!("in {} / out {}", i, o))
                                            }
                                            (Some(i), None) => Some(format!("in {}", i)),
                                            (None, Some(o)) => Some(format!("out {}", o)),
                                            (None, None) => None,
                                        };
                                        div()
                                            .flex()
                                            .flex_col()
                                            .gap_1()
                                            .p_2()
                                            .rounded_sm()
                                            .bg(rgb(BG_APP))
                                            .child(
                                                div()
                                                    .flex()
                                                    .flex_row()
                                                    .items_center()
                                                    .justify_between()
                                                    .text_size(px(10.5))
                                                    .text_color(rgb(FG_SUBTLE))
                                                    .child(ts)
                                                    .when_some(tok_label, |d, t| d.child(t)),
                                            )
                                            .child(render_markdown_blocks(&sum.content))
                                    })),
                            )
                        }),
                )
            })
    }

    fn render_subagent_drilldown_banner(
        &self,
        session_opt: &Option<SessionSummary>,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let root_title = session_opt
            .as_ref()
            .and_then(|s| s.title.as_deref())
            .filter(|t| !t.trim().is_empty())
            .unwrap_or("Session")
            .to_string();
        let Some(sub) = self.subagent_stack.last() else {
            return div().into_any_element();
        };
        let agent_type = sub
            .agent_type
            .as_deref()
            .filter(|t| !t.is_empty())
            .unwrap_or("subagent");
        let breadcrumb = format!("{root_title}  ›  Subagent: {agent_type} ({})", sub.agent_id);
        let desc = sub.description.clone();
        let stats_chip = match (sub.duration_ms, sub.total_tokens) {
            (Some(d), Some(t)) => Some(format!("{} · {}", format_duration_ms(d), format_tokens(t))),
            (Some(d), None) => Some(format_duration_ms(d)),
            (None, Some(t)) => Some(format_tokens(t)),
            (None, None) => None,
        };

        div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .gap_3()
            .px_4()
            .py_2()
            .bg(rgb(ACCENT_SOFT_BG))
            .border_b_1()
            .border_color(rgb(ACCENT))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_0p5()
                    .flex_1()
                    .overflow_hidden()
                    .child(
                        div()
                            .truncate()
                            .text_size(px(12.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(FG_PRIMARY))
                            .child(breadcrumb),
                    )
                    .when_some(desc.filter(|d| !d.is_empty()), |el, d| {
                        el.child(
                            div()
                                .truncate()
                                .text_size(px(11.))
                                .text_color(rgb(FG_MUTED))
                                .child(d),
                        )
                    }),
            )
            .when_some(stats_chip, |el, chip| {
                el.child(
                    div()
                        .flex_shrink_0()
                        .px_2()
                        .py(px(2.))
                        .rounded_sm()
                        .bg(rgb(BG_CARD))
                        .text_size(px(10.5))
                        .text_color(rgb(FG_MUTED))
                        .child(chip),
                )
            })
            .child(
                div()
                    .id("subagent-back-btn")
                    .flex_shrink_0()
                    .px_2p5()
                    .py_1()
                    .rounded_md()
                    .cursor_pointer()
                    .bg(rgb(BG_CARD))
                    .border_1()
                    .border_color(rgb(ACCENT))
                    .hover(|s| s.bg(rgb(BG_HOVER)))
                    .text_size(px(11.5))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(rgb(FG_PRIMARY))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.pop_subagent_drilldown(cx);
                    }))
                    .child("← Back to Session (Esc)"),
            )
            .into_any_element()
    }

    fn render_virtual_timeline_row(&mut self, ix: usize, cx: &mut Context<Self>) -> AnyElement {
        let item_opt = if let Some(sub) = self.subagent_stack.last() {
            sub.items.get(ix).cloned()
        } else {
            self.active_session
                .as_ref()
                .and_then(|s| s.items.get(ix).cloned())
        };

        let Some(item) = item_opt else {
            return div().h(px(4.)).into_any_element();
        };

        let is_highlighted = self.highlighted_message_uuid.as_deref().is_some_and(|u| {
            item.anchor_uuid == u || item.message_uuid == u || item.message.uuid == u
        });

        let card = match &item.kind {
            TimelineItemKind::Meta => self.render_meta_card(ix, &item, cx),
            TimelineItemKind::Thinking => self.render_standalone_thinking_card(ix, &item, cx),
            TimelineItemKind::Skill => self.render_skill_card(ix, &item, cx),
            TimelineItemKind::Workflow { call_index } => {
                self.render_workflow_item_card(ix, &item, *call_index)
            }
            TimelineItemKind::WorkflowTools {
                excluded_call_index,
            } => self.render_workflow_tools_card(ix, &item, *excluded_call_index, cx),
            TimelineItemKind::Message => {
                self.render_message_card(ix, &item, is_highlighted, cx)
            }
        };

        div()
            .w_full()
            .px_4()
            .py_1p5()
            .child(card)
            .into_any_element()
    }

    fn render_meta_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let key = format!("meta:{}", item.key);
        let expanded = self.expanded_keys.contains(&key);
        let text = item.message.text.as_deref().unwrap_or_default().trim();
        let preview: String = text
            .lines()
            .next()
            .unwrap_or("System metadata record")
            .chars()
            .take(96)
            .collect();
        let ts = format_timestamp_short(item.message.timestamp.as_deref());
        let toggle_key = key.clone();

        div()
            .flex()
            .flex_col()
            .w_full()
            .rounded_md()
            .bg(rgb(BG_PANEL))
            .border_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .child(
                div()
                    .id(ElementId::Name(format!("toggle-{key}").into()))
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .px_3()
                    .py_1p5()
                    .cursor_pointer()
                    .hover(|s| s.bg(rgb(BG_HOVER)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.toggle_timeline_disclosure(toggle_key.clone(), ix, cx);
                    }))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .flex_1()
                            .overflow_hidden()
                            .child(
                                div()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(if expanded { "▾" } else { "▸" }),
                            )
                            .child(
                                div()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(BG_CARD))
                                    .text_size(px(10.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(rgb(FG_MUTED))
                                    .child("System"),
                            )
                            .child(
                                div()
                                    .flex_1()
                                    .truncate()
                                    .text_size(px(11.5))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(preview),
                            ),
                    )
                    .child(
                        div()
                            .flex_shrink_0()
                            .text_size(px(10.5))
                            .text_color(rgb(FG_SUBTLE))
                            .child(ts),
                    ),
            )
            .when(expanded && !text.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .border_t_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .font_family(mono_font_family())
                        .text_size(px(11.5))
                        .line_height(px(17.5))
                        .text_color(rgb(FG_MUTED))
                        .child(text.to_string()),
                )
            })
            .into_any_element()
    }

    fn render_standalone_thinking_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let body = item
            .message
            .thinking
            .as_deref()
            .or(item.message.text.as_deref())
            .unwrap_or_default();
        self.render_thinking_disclosure(
            ix,
            format!("thinking-standalone:{}", item.key),
            body,
            cx,
        )
    }

    fn render_thinking_disclosure(
        &self,
        ix: usize,
        key: String,
        thinking: &str,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let expanded = self.expanded_keys.contains(&key);
        let trimmed = thinking.trim();
        let line_count = trimmed.lines().count().max(1);
        let first_line: String = trimmed
            .lines()
            .next()
            .unwrap_or("Reasoning trace")
            .chars()
            .take(88)
            .collect();
        let toggle_key = key.clone();

        div()
            .flex()
            .flex_col()
            .w_full()
            .rounded_md()
            .bg(rgb(BG_PANEL))
            .border_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .child(
                div()
                    .id(ElementId::Name(format!("toggle-{key}").into()))
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .px_3()
                    .py_1p5()
                    .cursor_pointer()
                    .hover(|s| s.bg(rgb(BG_HOVER)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.toggle_timeline_disclosure(toggle_key.clone(), ix, cx);
                    }))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .flex_1()
                            .overflow_hidden()
                            .child(
                                div()
                                    .text_size(px(10.5))
                                    .text_color(rgb(ACCENT))
                                    .child(if expanded { "▾" } else { "▸" }),
                            )
                            .child(
                                div()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .text_size(px(10.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(rgb(ACCENT))
                                    .child("Thinking"),
                            )
                            .child(
                                div()
                                    .flex_1()
                                    .truncate()
                                    .text_size(px(11.5))
                                    .text_color(rgb(FG_MUTED))
                                    .child(first_line),
                            ),
                    )
                    .child(
                        div()
                            .flex_shrink_0()
                            .text_size(px(10.5))
                            .text_color(rgb(FG_SUBTLE))
                            .child(format!("{line_count} lines")),
                    ),
            )
            .when(expanded && !trimmed.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .border_t_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .text_size(px(12.))
                        .line_height(px(18.))
                        .text_color(rgb(FG_MUTED))
                        .child(trimmed.to_string()),
                )
            })
            .into_any_element()
    }

    fn render_skill_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let key = format!("skill:{}", item.key);
        let expanded = self.expanded_keys.contains(&key);
        let skill_call = item.message.tool_calls.first();
        let label = skill_call
            .map(|c| {
                if c.arg_preview.is_empty() {
                    c.name.clone()
                } else {
                    format!("{} · {}", c.name, c.arg_preview)
                }
            })
            .or_else(|| item.message.text.clone())
            .unwrap_or_else(|| "Skill invocation".to_string());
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
            .trim()
            .to_string();
        let toggle_key = key.clone();

        div()
            .flex()
            .flex_col()
            .w_full()
            .rounded_md()
            .bg(rgb(BG_CARD))
            .border_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .child(
                div()
                    .id(ElementId::Name(format!("toggle-{key}").into()))
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .px_3()
                    .py_2()
                    .cursor_pointer()
                    .hover(|s| s.bg(rgb(BG_HOVER)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.toggle_timeline_disclosure(toggle_key.clone(), ix, cx);
                    }))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .flex_1()
                            .overflow_hidden()
                            .child(
                                div()
                                    .text_size(px(10.5))
                                    .text_color(rgb(ACCENT))
                                    .child(if expanded { "▾" } else { "▸" }),
                            )
                            .child(
                                div()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .text_size(px(10.5))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(ACCENT))
                                    .child("Skill"),
                            )
                            .child(
                                div()
                                    .flex_1()
                                    .truncate()
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(rgb(FG_PRIMARY))
                                    .child(label),
                            ),
                    )
                    .when(!skill_md.is_empty(), |el| {
                        el.child(
                            div()
                                .text_size(px(10.5))
                                .text_color(rgb(FG_SUBTLE))
                                .child(if expanded {
                                    "Hide SKILL.md"
                                } else {
                                    "View SKILL.md"
                                }),
                        )
                    }),
            )
            .when(expanded && !skill_md.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2p5()
                        .border_t_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .bg(rgb(BG_PANEL))
                        .child(render_markdown_blocks(&skill_md)),
                )
            })
            .into_any_element()
    }

    fn render_workflow_item_card(
        &self,
        _ix: usize,
        item: &TimelineItem,
        call_index: usize,
    ) -> AnyElement {
        let wf_opt = item
            .message
            .tool_calls
            .get(call_index)
            .and_then(|c| c.workflow.clone())
            .or_else(|| {
                item.message
                    .tool_calls
                    .iter()
                    .find_map(|c| c.workflow.clone())
            });
        let Some(wf) = wf_opt else {
            return div()
                .p_3()
                .rounded_md()
                .bg(rgb(BG_CARD))
                .border_1()
                .border_color(rgb(BORDER_HAIRLINE))
                .text_size(px(12.))
                .text_color(rgb(FG_MUTED))
                .child("Workflow execution record")
                .into_any_element();
        };
        Self::render_workflow_detail_card(&wf)
    }

    fn render_workflow_detail_card(wf: &WorkflowDetail) -> AnyElement {
        let name = wf
            .workflow_name
            .as_deref()
            .filter(|n| !n.is_empty())
            .unwrap_or("Workflow Run")
            .to_string();
        let status = wf
            .status
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or("completed")
            .to_string();

        // Group agents deterministically by phase
        let mut phases: BTreeMap<String, Vec<&WorkflowAgentDetail>> = BTreeMap::new();
        for agent in &wf.agents {
            let phase = agent
                .phase
                .as_deref()
                .filter(|p| !p.is_empty())
                .unwrap_or("Execution")
                .to_string();
            phases.entry(phase).or_default().push(agent);
        }

        div()
            .flex()
            .flex_col()
            .gap_2()
            .w_full()
            .p_3()
            .rounded_md()
            .bg(rgb(BG_CARD))
            .border_1()
            .border_color(rgb(ACCENT_DEEP))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .text_size(px(10.5))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(ACCENT))
                                    .child("Workflow"),
                            )
                            .child(
                                div()
                                    .text_size(px(12.5))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                                    .child(name),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(BG_APP))
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_PRIMARY))
                                    .child(status),
                            )
                            .when_some(wf.duration_ms, |el, ms| {
                                el.child(
                                    div()
                                        .text_size(px(11.))
                                        .text_color(rgb(FG_MUTED))
                                        .child(format_duration_ms(ms)),
                                )
                            })
                            .when_some(wf.total_tokens, |el, tok| {
                                el.child(
                                    div()
                                        .text_size(px(11.))
                                        .text_color(rgb(FG_MUTED))
                                        .child(format_tokens(tok)),
                                )
                            }),
                    ),
            )
            .when(!phases.is_empty(), |el| {
                el.child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1p5()
                        .children(phases.into_iter().map(|(phase_name, agents)| {
                            div()
                                .flex()
                                .flex_col()
                                .rounded_sm()
                                .bg(rgb(BG_PANEL))
                                .border_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .child(
                                    div()
                                        .px_2p5()
                                        .py_1()
                                        .border_b_1()
                                        .border_color(rgb(BORDER_HAIRLINE))
                                        .text_size(px(10.5))
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(rgb(FG_MUTED))
                                        .child(format!("Phase: {phase_name}")),
                                )
                                .children(agents.into_iter().map(|ag| {
                                    let label = ag
                                        .label
                                        .as_deref()
                                        .filter(|l| !l.is_empty())
                                        .unwrap_or(&ag.agent_id)
                                        .to_string();
                                    let state = ag.state.clone().unwrap_or_else(|| "done".into());
                                    let metrics = match (ag.duration_ms, ag.tokens) {
                                        (Some(d), Some(t)) => format!(
                                            "{} · {}",
                                            format_duration_ms(d),
                                            format_tokens(t)
                                        ),
                                        (Some(d), None) => format_duration_ms(d),
                                        (None, Some(t)) => format_tokens(t),
                                        (None, None) => String::new(),
                                    };
                                    div()
                                        .flex()
                                        .flex_row()
                                        .items_center()
                                        .justify_between()
                                        .px_2p5()
                                        .py_1()
                                        .text_size(px(11.))
                                        .child(
                                            div()
                                                .font_family(mono_font_family())
                                                .text_color(rgb(FG_PRIMARY))
                                                .child(label),
                                        )
                                        .child(
                                            div()
                                                .flex()
                                                .flex_row()
                                                .items_center()
                                                .gap_2()
                                                .text_color(rgb(FG_SUBTLE))
                                                .when(!metrics.is_empty(), |d| d.child(metrics))
                                                .child(state),
                                        )
                                }))
                        })),
                )
            })
            .into_any_element()
    }

    fn render_workflow_tools_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        excluded_call_index: usize,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let calls: Vec<(usize, &AssembledToolCall)> = item
            .message
            .tool_calls
            .iter()
            .enumerate()
            .filter(|(i, _)| *i != excluded_call_index)
            .collect();

        div()
            .flex()
            .flex_col()
            .gap_1p5()
            .w_full()
            .p_3()
            .rounded_md()
            .bg(rgb(BG_CARD))
            .border_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .children(
                calls
                    .into_iter()
                    .map(|(call_ix, call)| self.render_tool_call_card(ix, &item.key, call_ix, call, cx)),
            )
            .into_any_element()
    }

    fn render_message_card(
        &self,
        ix: usize,
        item: &TimelineItem,
        is_highlighted: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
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
        let model_badge = msg.model.clone().filter(|m| !m.is_empty());
        let body_text = msg
            .text
            .as_deref()
            .map(str::trim)
            .filter(|t| !t.is_empty());

        div()
            .flex()
            .flex_row()
            .items_stretch()
            .w_full()
            .rounded_md()
            .overflow_hidden()
            .bg(if is_prompt {
                rgb(BG_SELECTED)
            } else {
                rgb(BG_CARD)
            })
            .border_1()
            .border_color(if is_highlighted {
                rgb(ACCENT)
            } else {
                rgb(BORDER_HAIRLINE)
            })
            .when(is_prompt, |el| {
                el.child(div().w(px(3.5)).flex_shrink_0().bg(rgb(ACCENT)))
            })
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2p5()
                    .flex_1()
                    .overflow_hidden()
                    .p_3p5()
                    // Role & provenance header
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .justify_between()
                            .gap_2()
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .child(
                                        div()
                                            .text_size(px(12.))
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_color(if is_prompt {
                                                rgb(ACCENT)
                                            } else {
                                                rgb(FG_PRIMARY)
                                            })
                                            .child(role_title),
                                    )
                                    .when_some(model_badge, |el, m| {
                                        el.child(
                                            div()
                                                .px_1p5()
                                                .py(px(1.))
                                                .rounded_xs()
                                                .bg(rgb(BG_PANEL))
                                                .font_family(mono_font_family())
                                                .text_size(px(10.))
                                                .text_color(rgb(FG_MUTED))
                                                .child(m),
                                        )
                                    })
                                    .when(is_highlighted, |el| {
                                        el.child(
                                            div()
                                                .px_1p5()
                                                .rounded_xs()
                                                .bg(rgb(ACCENT_SOFT_BG))
                                                .text_size(px(10.))
                                                .text_color(rgb(ACCENT))
                                                .child("Matched Evidence"),
                                        )
                                    }),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_SUBTLE))
                                    .when_some(token_badge, |el, t| el.child(t))
                                    .when_some(duration_badge, |el, d| el.child(format!("· {d}")))
                                    .child(ts),
                            ),
                    )
                    // Attached thinking disclosure (if any)
                    .when_some(
                        msg.thinking
                            .as_deref()
                            .filter(|t| !t.trim().is_empty()),
                        |el, thinking| {
                            el.child(self.render_thinking_disclosure(
                                ix,
                                format!("msg-think:{}", item.key),
                                thinking,
                                cx,
                            ))
                        },
                    )
                    // Primary message text
                    .when_some(body_text, |el, text| el.child(render_markdown_blocks(text)))
                    // Tool calls disclosure list
                    .when(!msg.tool_calls.is_empty(), |el| {
                        el.child(
                            div().flex().flex_col().gap_1p5().children(
                                msg.tool_calls.iter().enumerate().map(|(call_ix, call)| {
                                    self.render_tool_call_card(ix, &item.key, call_ix, call, cx)
                                }),
                            ),
                        )
                    }),
            )
            .into_any_element()
    }

    fn render_tool_call_card(
        &self,
        item_ix: usize,
        item_key: &str,
        call_ix: usize,
        call: &AssembledToolCall,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let key = format!("tool:{item_key}:{}:{call_ix}", call.id);
        let expanded = self.expanded_keys.contains(&key);
        let is_error = call.result.as_ref().is_some_and(|r| r.is_error);
        let subagent_opt = call.subagent.clone();
        let toggle_key = key.clone();
        let full_lines_key = format!("{key}:all-lines");
        let show_all_lines = self.expanded_keys.contains(&full_lines_key);

        div()
            .flex()
            .flex_col()
            .w_full()
            .rounded_md()
            .overflow_hidden()
            .bg(rgb(BG_PANEL))
            .border_1()
            .border_color(if is_error {
                rgb(DIFF_DEL_FG)
            } else {
                rgb(BORDER_HAIRLINE)
            })
            .child(
                div()
                    .id(ElementId::Name(format!("hdr-{key}").into()))
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .px_2p5()
                    .py_1p5()
                    .cursor_pointer()
                    .hover(|s| s.bg(rgb(BG_HOVER)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.toggle_timeline_disclosure(toggle_key.clone(), item_ix, cx);
                    }))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .flex_1()
                            .overflow_hidden()
                            .child(
                                div()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_MUTED))
                                    .child(if expanded { "▾" } else { "▸" }),
                            )
                            .child(
                                div()
                                    .flex_shrink_0()
                                    .px_1p5()
                                    .py(px(1.))
                                    .rounded_xs()
                                    .bg(rgb(BG_CARD))
                                    .font_family(mono_font_family())
                                    .text_size(px(11.))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                                    .child(call.name.clone()),
                            )
                            .when(!call.arg_preview.is_empty(), |el| {
                                el.child(
                                    div()
                                        .flex_1()
                                        .truncate()
                                        .font_family(mono_font_family())
                                        .text_size(px(11.))
                                        .text_color(rgb(FG_MUTED))
                                        .child(call.arg_preview.clone()),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .flex_shrink_0()
                            .when(is_error, |el| {
                                el.child(
                                    div()
                                        .px_1p5()
                                        .rounded_xs()
                                        .bg(rgb(DIFF_DEL_BG))
                                        .text_size(px(10.))
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(rgb(DIFF_DEL_FG))
                                        .child("error"),
                                )
                            })
                            .when_some(subagent_opt, |el, sub| {
                                let sub_type = sub
                                    .agent_type
                                    .as_deref()
                                    .filter(|t| !t.is_empty())
                                    .unwrap_or("agent")
                                    .to_string();
                                let btn_id =
                                    ElementId::Name(format!("sub-drill-{key}").into());
                                el.child(
                                    div()
                                        .id(btn_id)
                                        .px_2()
                                        .py(px(2.))
                                        .rounded_sm()
                                        .cursor_pointer()
                                        .bg(rgb(ACCENT_SOFT_BG))
                                        .border_1()
                                        .border_color(rgb(ACCENT))
                                        .hover(|s| s.bg(rgb(BG_SELECTED)))
                                        .text_size(px(10.5))
                                        .font_weight(FontWeight::MEDIUM)
                                        .text_color(rgb(ACCENT))
                                        .on_mouse_down(MouseButton::Left, |_, _, cx| {
                                            cx.stop_propagation();
                                        })
                                        .on_click(cx.listener(move |this, _, _, cx| {
                                            cx.stop_propagation();
                                            this.drill_into_subagent(&sub, cx);
                                        }))
                                        .child(format!("Subagent: {sub_type} →")),
                                )
                            }),
                    ),
            )
            .when(expanded, |el| {
                let formatted = format_tool_body(call);
                el.child(
                    div()
                        .border_t_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .bg(rgb(BG_CODE))
                        .child(self.render_formatted_tool_body(
                            item_ix,
                            full_lines_key,
                            show_all_lines,
                            formatted,
                            cx,
                        )),
                )
            })
            .into_any_element()
    }

    fn render_formatted_tool_body(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all_lines: bool,
        body: FormattedToolBody,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        match body {
            FormattedToolBody::Diff {
                diff,
                output_chip,
                is_error,
            } => self.render_diff_tool_body(
                item_ix,
                full_lines_key,
                show_all_lines,
                diff,
                output_chip,
                is_error,
                cx,
            ),
            FormattedToolBody::Terminal {
                command,
                description,
                output,
                is_error,
            } => self.render_terminal_tool_body(
                item_ix,
                full_lines_key,
                show_all_lines,
                command,
                description,
                output,
                is_error,
                cx,
            ),
            FormattedToolBody::CodeAct {
                source,
                status,
                cell_id,
                blocks,
                truncated,
            } => Self::render_code_act_tool_body(source, status, cell_id, blocks, truncated),
            FormattedToolBody::FileContent {
                label,
                path,
                lines,
                output_chip,
                is_error,
            } => self.render_file_content_tool_body(
                item_ix,
                full_lines_key,
                show_all_lines,
                label,
                path,
                lines,
                output_chip,
                is_error,
                cx,
            ),
            FormattedToolBody::Structured {
                arg_fields,
                pretty_input,
                pretty_output,
                is_error,
            } => self.render_structured_tool_body(
                item_ix,
                full_lines_key,
                show_all_lines,
                arg_fields,
                pretty_input,
                pretty_output,
                is_error,
                cx,
            ),
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn render_diff_tool_body(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all: bool,
        diff: DiffBlock,
        output_chip: Option<String>,
        is_error: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mono = mono_font_family();
        let total_lines = diff.lines.len();
        let visible_count = if show_all {
            total_lines
        } else {
            total_lines.min(COLLAPSED_DIFF_LIMIT)
        };

        div()
            .flex()
            .flex_col()
            .w_full()
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .px_3()
                    .py_1p5()
                    .bg(rgb(BG_PANEL))
                    .border_b_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .when_some(diff.file_path.clone(), |el, p| {
                                el.child(
                                    div()
                                        .font_family(mono)
                                        .text_size(px(11.))
                                        .text_color(rgb(FG_PRIMARY))
                                        .child(p),
                                )
                            })
                            .child(
                                div()
                                    .font_family(mono)
                                    .text_size(px(11.))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(DIFF_ADD_FG))
                                    .child(format!("+{}", diff.additions)),
                            )
                            .child(
                                div()
                                    .font_family(mono)
                                    .text_size(px(11.))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(DIFF_DEL_FG))
                                    .child(format!("-{}", diff.deletions)),
                            ),
                    )
                    .when_some(output_chip, |el, chip| {
                        el.child(
                            div()
                                .text_size(px(10.5))
                                .text_color(if is_error {
                                    rgb(DIFF_DEL_FG)
                                } else {
                                    rgb(FG_SUBTLE)
                                })
                                .child(chip),
                        )
                    }),
            )
            .children(diff.lines.into_iter().take(visible_count).map(|line| {
                let (row_bg, fg, prefix) = match line.kind {
                    DiffLineKind::Add => (DIFF_ADD_BG, DIFF_ADD_FG, "+"),
                    DiffLineKind::Del => (DIFF_DEL_BG, DIFF_DEL_FG, "-"),
                    DiffLineKind::Context => (BG_CODE, FG_MUTED, " "),
                };
                let old_s = line
                    .old_no
                    .map(|n| format!("{n:>4}"))
                    .unwrap_or_else(|| "    ".to_string());
                let new_s = line
                    .new_no
                    .map(|n| format!("{n:>4}"))
                    .unwrap_or_else(|| "    ".to_string());
                div()
                    .flex()
                    .flex_row()
                    .w_full()
                    .px_2p5()
                    .py(px(1.))
                    .bg(rgb(row_bg))
                    .font_family(mono)
                    .text_size(px(11.5))
                    .line_height(px(16.5))
                    .child(
                        div()
                            .w(px(74.))
                            .flex_shrink_0()
                            .text_color(rgb(FG_SUBTLE))
                            .child(format!("{old_s} {new_s}")),
                    )
                    .child(
                        div()
                            .w(px(14.))
                            .flex_shrink_0()
                            .text_color(rgb(fg))
                            .child(prefix),
                    )
                    .child(div().flex_1().text_color(rgb(fg)).child(line.text))
            }))
            .when(total_lines > COLLAPSED_DIFF_LIMIT, |el| {
                el.child(self.render_show_all_lines_button(
                    item_ix,
                    full_lines_key,
                    show_all,
                    total_lines,
                    cx,
                ))
            })
            .into_any_element()
    }

    #[allow(clippy::too_many_arguments)]
    fn render_terminal_tool_body(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all: bool,
        command: String,
        description: Option<String>,
        output: String,
        is_error: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mono = mono_font_family();
        let lines: Vec<&str> = output.lines().collect();
        let total = lines.len();
        let shown_text = if show_all || total <= COLLAPSED_LINE_LIMIT {
            output.clone()
        } else {
            lines[..COLLAPSED_LINE_LIMIT].join("\n")
        };

        div()
            .flex()
            .flex_col()
            .w_full()
            .when_some(description.filter(|d| !d.is_empty()), |el, desc| {
                el.child(
                    div()
                        .px_3()
                        .pt_2()
                        .text_size(px(11.))
                        .text_color(rgb(FG_SUBTLE))
                        .child(desc),
                )
            })
            .child(
                div()
                    .px_3()
                    .py_2()
                    .border_b_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .font_family(mono)
                    .text_size(px(11.5))
                    .text_color(rgb(ACCENT))
                    .child(format!("$ {command}")),
            )
            .when(!shown_text.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .font_family(mono)
                        .text_size(px(11.5))
                        .line_height(px(17.))
                        .text_color(if is_error {
                            rgb(DIFF_DEL_FG)
                        } else {
                            rgb(FG_PRIMARY)
                        })
                        .child(shown_text),
                )
            })
            .when(total > COLLAPSED_LINE_LIMIT, |el| {
                el.child(self.render_show_all_lines_button(
                    item_ix,
                    full_lines_key,
                    show_all,
                    total,
                    cx,
                ))
            })
            .into_any_element()
    }

    fn render_code_act_tool_body(
        source: String,
        status: String,
        cell_id: Option<String>,
        blocks: Vec<String>,
        truncated: bool,
    ) -> AnyElement {
        let mono = mono_font_family();
        let numbered_js: String = source
            .lines()
            .enumerate()
            .map(|(i, l)| format!("{:>3} │ {l}", i + 1))
            .collect::<Vec<_>>()
            .join("\n");

        div()
            .flex()
            .flex_col()
            .w_full()
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .px_3()
                    .py_1p5()
                    .bg(rgb(BG_PANEL))
                    .border_b_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .text_size(px(10.5))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(ACCENT))
                                    .child("CodeAct JS"),
                            )
                            .when_some(cell_id, |el, cid| {
                                el.child(
                                    div()
                                        .font_family(mono)
                                        .text_color(rgb(FG_SUBTLE))
                                        .child(format!("cell:{cid}")),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .when(truncated, |el| {
                                el.child(
                                    div()
                                        .px_1()
                                        .rounded_xs()
                                        .bg(rgb(WARNING_BG))
                                        .text_color(rgb(WARNING_FG))
                                        .child("truncated"),
                                )
                            })
                            .child(div().text_color(rgb(FG_MUTED)).child(status)),
                    ),
            )
            .when(!numbered_js.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .font_family(mono)
                        .text_size(px(11.5))
                        .line_height(px(17.))
                        .text_color(rgb(FG_PRIMARY))
                        .child(numbered_js),
                )
            })
            .children(blocks.into_iter().map(|blk| {
                div()
                    .px_3()
                    .py_2()
                    .border_t_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .bg(rgb(BG_APP))
                    .font_family(mono)
                    .text_size(px(11.))
                    .line_height(px(16.5))
                    .text_color(rgb(FG_MUTED))
                    .child(blk)
            }))
            .into_any_element()
    }

    #[allow(clippy::too_many_arguments)]
    fn render_file_content_tool_body(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all: bool,
        label: String,
        path: Option<String>,
        lines: Vec<(String, String)>,
        output_chip: Option<String>,
        is_error: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mono = mono_font_family();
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

        div()
            .flex()
            .flex_col()
            .w_full()
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .px_3()
                    .py_1p5()
                    .bg(rgb(BG_PANEL))
                    .border_b_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .text_size(px(11.))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_2()
                            .child(div().text_color(rgb(ACCENT)).child(label))
                            .when_some(path, |el, p| {
                                el.child(
                                    div()
                                        .font_family(mono)
                                        .text_color(rgb(FG_PRIMARY))
                                        .child(p),
                                )
                            }),
                    )
                    .when_some(output_chip, |el, chip| {
                        el.child(div().text_color(rgb(FG_SUBTLE)).child(chip))
                    }),
            )
            .when(!rendered_lines.is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .font_family(mono)
                        .text_size(px(11.5))
                        .line_height(px(17.))
                        .text_color(if is_error {
                            rgb(DIFF_DEL_FG)
                        } else {
                            rgb(FG_PRIMARY)
                        })
                        .child(rendered_lines),
                )
            })
            .when(total > COLLAPSED_LINE_LIMIT, |el| {
                el.child(self.render_show_all_lines_button(
                    item_ix,
                    full_lines_key,
                    show_all,
                    total,
                    cx,
                ))
            })
            .into_any_element()
    }

    #[allow(clippy::too_many_arguments)]
    fn render_structured_tool_body(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all: bool,
        arg_fields: Vec<(String, String)>,
        pretty_input: String,
        pretty_output: Option<String>,
        is_error: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mono = mono_font_family();
        let out_str = pretty_output.unwrap_or_default();
        let out_lines: Vec<&str> = out_str.lines().collect();
        let total_out_lines = out_lines.len();
        let shown_out = if show_all || total_out_lines <= COLLAPSED_LINE_LIMIT {
            out_str.clone()
        } else {
            out_lines[..COLLAPSED_LINE_LIMIT].join("\n")
        };

        div()
            .flex()
            .flex_col()
            .w_full()
            .child(if !arg_fields.is_empty() {
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .px_3()
                    .py_2()
                    .children(arg_fields.into_iter().map(|(k, v)| {
                        div()
                            .flex()
                            .flex_row()
                            .items_start()
                            .gap_2()
                            .font_family(mono)
                            .text_size(px(11.))
                            .child(
                                div()
                                    .w(px(110.))
                                    .flex_shrink_0()
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(k),
                            )
                            .child(div().flex_1().text_color(rgb(FG_PRIMARY)).child(v))
                    }))
                    .into_any_element()
            } else if !pretty_input.trim().is_empty() {
                div()
                    .px_3()
                    .py_2()
                    .font_family(mono)
                    .text_size(px(11.))
                    .line_height(px(16.5))
                    .text_color(rgb(FG_PRIMARY))
                    .child(pretty_input)
                    .into_any_element()
            } else {
                div().into_any_element()
            })
            .when(!shown_out.trim().is_empty(), |el| {
                el.child(
                    div()
                        .px_3()
                        .py_2()
                        .border_t_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .bg(rgb(BG_APP))
                        .font_family(mono)
                        .text_size(px(11.))
                        .line_height(px(16.5))
                        .text_color(if is_error {
                            rgb(DIFF_DEL_FG)
                        } else {
                            rgb(FG_MUTED)
                        })
                        .child(shown_out),
                )
            })
            .when(total_out_lines > COLLAPSED_LINE_LIMIT, |el| {
                el.child(self.render_show_all_lines_button(
                    item_ix,
                    full_lines_key,
                    show_all,
                    total_out_lines,
                    cx,
                ))
            })
            .into_any_element()
    }

    fn render_show_all_lines_button(
        &self,
        item_ix: usize,
        full_lines_key: String,
        show_all: bool,
        total_lines: usize,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let btn_id: SharedString = format!("lines-btn-{full_lines_key}").into();
        div()
            .id(ElementId::Name(btn_id))
            .w_full()
            .px_3()
            .py_1p5()
            .cursor_pointer()
            .bg(rgb(BG_PANEL))
            .hover(|s| s.bg(rgb(BG_HOVER)))
            .border_t_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .text_size(px(11.))
            .font_weight(FontWeight::MEDIUM)
            .text_color(rgb(ACCENT))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.toggle_timeline_disclosure(full_lines_key.clone(), item_ix, cx);
            }))
            .child(if show_all {
                format!("Collapse output ({total_lines} lines)")
            } else {
                format!("Show all {total_lines} lines")
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_markdown_headings_code_fences_and_lists() {
        let md = "# Title\n\n- bullet one\n- bullet two\n\n```rust\nlet x = 1;\n```\n\nDone.";
        let blocks = parse_markdown_blocks(md);
        assert_eq!(
            blocks,
            vec![
                MarkdownBlock::Heading {
                    level: 1,
                    text: "Title".into()
                },
                MarkdownBlock::ListItem {
                    marker: "•".into(),
                    text: "bullet one".into()
                },
                MarkdownBlock::ListItem {
                    marker: "•".into(),
                    text: "bullet two".into()
                },
                MarkdownBlock::Code {
                    lang: Some("rust".into()),
                    code: "let x = 1;".into()
                },
                MarkdownBlock::Paragraph("Done.".into()),
            ]
        );
    }
}
