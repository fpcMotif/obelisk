// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::borrow::Cow;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};

use obelisk_store::{SessionSummaryRow, SubagentRow, SummaryRow, WorkflowRow};
use rune::{Cursor, El, GrowthSpec, ScrollSpec, Tx, col, memo, row, spacer, text};
use rune_kit::{
    Badge, BadgeVariant, Button, ButtonVariant, Case, CodeView, Collapsible, ControlSize,
    IconButton, IconButtonVariant, Kit, Markdown, ScrollBar, markdown,
};
use rune_theme_opencode::icons;

use crate::app::ObeliskApp;
use crate::diff_format::render_file_diffs;
use crate::theme::{
    format_bytes, format_clock_time, format_duration_ms, format_short_timestamp, obelisk_tokens,
    render_provider_badge,
};
use crate::timeline_model::{
    MessageRoleKind, PreparedToolCall, PreparedToolKind, TimelineEntry, TimelineEntryKind,
};

pub fn render_timeline_pane(s: &ObeliskApp, k: &Kit) -> El {
    if s.selected_session_id.is_none() && s.active_subagent.is_none() {
        return col()
            .key("timeline-empty")
            .w_full()
            .h_full()
            .padding(32.0)
            .gap(8.0)
            .center()
            .fill(k.c.bg_base)
            .child(
                text("Select a session to inspect its canonical transcript")
                    .font(k.ty.body_medium)
                    .color(k.c.text_strong),
            )
            .child(
                text("Evidence-first timeline with collapsible reasoning, diffs, tool outputs, subagents, and workflows.")
                    .font(k.ty.text_small)
                    .color(k.c.text_muted),
            );
    }

    let mut pane = col()
        .key("timeline-pane")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(k.c.bg_base);

    if let Some(sub) = &s.active_subagent {
        pane = pane.child(render_subagent_breadcrumb(
            &sub.agent_id,
            &sub.label,
            s.main_session_detail
                .as_ref()
                .and_then(|d| d.session.as_ref()),
            k,
        ));
    }

    if let Some(session) = s.current_session_summary() {
        pane = pane.child(render_session_header(session, s, k));
    }

    let timeline = s.current_timeline();
    if !timeline.summaries.is_empty() || !timeline.unattached_workflows.is_empty() {
        pane = pane.child(render_session_supplements(
            &timeline.summaries,
            &timeline.unattached_workflows,
            s,
            k,
        ));
    }

    if timeline.entries.is_empty() {
        pane = pane.child(
            col()
                .key("timeline-no-entries")
                .w_full()
                .grow(1.0)
                .padding(28.0)
                .center()
                .child(
                    text("No visible transcript messages recorded for this view.")
                        .font(k.ty.text_small)
                        .color(k.c.text_muted),
                ),
        );
        return pane;
    }

    pane.child(render_virtual_timeline(s, k))
}

fn render_subagent_breadcrumb(
    agent_id: &str,
    label: &str,
    parent_session: Option<&SessionSummaryRow>,
    k: &Kit,
) -> El {
    let tok = obelisk_tokens(k.dark);
    let parent_title = parent_session
        .map(SessionSummaryRow::display_title)
        .unwrap_or("Parent Session");

    row()
        .key("subagent-breadcrumb")
        .w_full()
        .px(16.0)
        .py(8.0)
        .gap(10.0)
        .center_y()
        .fill(tok.workflow_bg)
        .border_sides([0.0, 0.0, 1.0, 0.0], tok.workflow_border)
        .child(
            Button::new("← Back to Session")
                .control_size(ControlSize::Regular)
                .variant(ButtonVariant::Contrast)
                .on_press(|s: &mut ObeliskApp, tx: &mut Tx| {
                    s.back_to_main_session(tx);
                })
                .build(k)
                .key("btn-back-to-session"),
        )
        .child(
            Badge::new("SUBAGENT")
                .variant(BadgeVariant::Warning)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            text(format!("{parent_title}  /  {label} ({agent_id})"))
                .font(k.ty.mono)
                .color(k.c.text_strong)
                .shrink()
                .min_w(0.0)
                .truncate_middle(),
        )
}

fn render_session_header(session: &SessionSummaryRow, s: &ObeliskApp, k: &Kit) -> El {
    let title = session.display_title().to_owned();
    let project_display = session
        .project_path
        .as_deref()
        .filter(|p| !p.is_empty())
        .map(str::to_owned)
        .unwrap_or_else(|| session.project_label());

    let mut top_row = row()
        .w_full()
        .gap(8.0)
        .center_y()
        .child(
            text(title)
                .font(k.ty.body_medium)
                .color(k.c.text_strong)
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .truncate(),
        )
        .child(render_provider_badge(&session.source, k));

    if let Some(started_by) = session.started_by.as_deref().filter(|v| !v.is_empty()) {
        top_row = top_row.child(
            Badge::new(format!("started_by:{started_by}"))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );
    }

    let mut meta_row = row().w_full().flex_wrap().gap(8.0).center_y().child(
        text(project_display.clone())
            .font(k.ty.mono)
            .color(k.c.text_muted)
            .shrink()
            .min_w(0.0)
            .truncate_middle(),
    );

    let copy_path = project_display.clone();
    meta_row = meta_row.child(
        IconButton::new(&icons::COPY)
            .control_size(ControlSize::Small)
            .variant(IconButtonVariant::GhostMuted)
            .help("Copy project path")
            .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                tx.copy(&copy_path);
            })
            .build(k)
            .key("btn-copy-session-path"),
    );

    if let Some(reveal_target) = session
        .jsonl_path
        .as_deref()
        .or(session.project_path.as_deref())
        .filter(|p| !p.is_empty())
    {
        let target = reveal_target.to_owned();
        meta_row = meta_row.child(
            IconButton::new(&icons::FOLDER)
                .control_size(ControlSize::Small)
                .variant(IconButtonVariant::GhostMuted)
                .help("Reveal transcript or project in file manager")
                .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                    let _ = tx.reveal_path(&target);
                })
                .build(k)
                .key("btn-reveal-session-path"),
        );
    }

    if let Some(branch) = session.git_branch.as_deref().filter(|b| !b.is_empty()) {
        meta_row = meta_row.child(
            Badge::new(format!("⎇ {branch}"))
                .variant(BadgeVariant::Neutral)
                .mono()
                .non_live()
                .build(k),
        );
    }

    let visible_msgs = s.current_timeline().entries.len();
    meta_row = meta_row
        .child(
            Badge::new(format!(
                "{visible_msgs} turns ({} raw)",
                session.message_count
            ))
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k),
        )
        .child(
            text(format!(
                "{} → {}",
                format_short_timestamp(session.started_at.as_deref()),
                format_short_timestamp(session.ended_at.as_deref())
            ))
            .font(k.ty.mono)
            .color(k.c.text_faint),
        );

    col()
        .key("timeline-header")
        .w_full()
        .px(18.0)
        .py(10.0)
        .gap(6.0)
        .fill(k.c.layer_01)
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
        .child(top_row)
        .child(meta_row)
}

fn render_session_supplements(
    summaries: &[SummaryRow],
    unattached_workflows: &[WorkflowRow],
    s: &ObeliskApp,
    k: &Kit,
) -> El {
    let mut wrap = col()
        .key("timeline-supplements")
        .w_full()
        .px(18.0)
        .py(8.0)
        .gap(6.0)
        .fill(k.c.bg_deep)
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak);

    for sum in summaries {
        let disc_key = format!("summary-{}", sum.id);
        let is_open = s.is_disclosure_open(&disc_key);
        let src_label = sum
            .source
            .as_deref()
            .filter(|v| !v.is_empty())
            .unwrap_or("summary");
        let content = sum.content.as_deref().unwrap_or("");
        let preview: String = content
            .lines()
            .next()
            .unwrap_or("Session summary")
            .chars()
            .take(72)
            .collect();

        let mut badges = row().gap(6.0).center_y();
        if let (Some(inp), Some(out)) = (sum.input_tokens, sum.output_tokens) {
            badges = badges.child(
                Badge::new(format!("in {inp} / out {out}"))
                    .variant(BadgeVariant::Subtle)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }

        let toggle_key = disc_key.clone();
        wrap = wrap.child(
            Collapsible::new(format!("{src_label} — {preview}"), is_open)
                .key(disc_key)
                .control_size(ControlSize::Small)
                .arrow_start()
                .arrow_always()
                .fill(k.c.layer_01)
                .header_fill(k.c.layer_02)
                .radius(k.radius.sm)
                .trailing(badges)
                .on_toggle(move |s: &mut ObeliskApp| {
                    s.toggle_disclosure(&toggle_key);
                })
                .child(
                    col().w_full().padding(10.0).child(
                        Markdown::new(content)
                            .selectable(true)
                            .wrap_anywhere(true)
                            .scroll_wide(true)
                            .build(k),
                    ),
                )
                .build(k)
                .border(1.0, k.c.border_weak),
        );
    }

    for wf in unattached_workflows {
        wrap = wrap.child(render_workflow_card(wf, k));
    }

    wrap
}

fn render_virtual_timeline(s: &ObeliskApp, k: &Kit) -> El {
    let kit = k.clone();
    let count = s.current_timeline().entries.len();

    col()
        .key("timeline-scroll")
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec {
            stick_bottom: false,
        })
        .child(
            col()
                .key("timeline-rows")
                .w_full()
                .px(18.0)
                .py(14.0)
                .gap(12.0)
                .growth(GrowthSpec::default())
                .virtual_rows_version((s.timeline_revision, k.dark))
                .virtual_row_estimates(|s: &ObeliskApp, i| {
                    s.current_timeline().entries[i].estimated_height()
                })
                .virtual_rows(
                    count,
                    96.0,
                    |s: &ObeliskApp, i| {
                        Cow::Borrowed(s.current_timeline().entries[i].row_key.as_str())
                    },
                    move |s: &ObeliskApp, i| {
                        let entry = &s.current_timeline().entries[i];
                        let state_hash = entry_ui_state_hash(s, entry);
                        let active_search = s.active_highlight_query();
                        let is_focused =
                            s.focused_message_uuid.as_deref() == Some(entry.message_uuid.as_str());
                        memo(
                            &entry.row_key,
                            (entry.revision, state_hash, is_focused, kit.dark),
                            || {
                                // Outer wrapper receives the virtual row's key (`entry.row_key`),
                                // preserving inner `Collapsible` keys (`tool-*`, `thinking-*`, etc.)
                                col().w_full().child(render_timeline_entry(
                                    entry,
                                    s,
                                    &active_search,
                                    is_focused,
                                    &kit,
                                ))
                            },
                        )
                    },
                ),
        )
        .scroll_bar(k)
}

fn entry_ui_state_hash(s: &ObeliskApp, entry: &TimelineEntry) -> u64 {
    let mut h = DefaultHasher::new();
    s.active_highlight_query().hash(&mut h);
    match &entry.kind {
        TimelineEntryKind::Meta { message, .. } => {
            let key = format!("meta-{}", message.uuid);
            s.is_disclosure_open(&key).hash(&mut h);
        }
        TimelineEntryKind::Skill { call, .. } => {
            let key = format!("skill-{}", call.id);
            s.is_disclosure_open(&key).hash(&mut h);
        }
        TimelineEntryKind::StandaloneThinking { message, .. } => {
            let key = format!("thinking-{}", message.uuid);
            s.is_disclosure_open(&key).hash(&mut h);
        }
        TimelineEntryKind::Message { message, tools, .. } => {
            let think_key = format!("thinking-{}", message.uuid);
            s.is_disclosure_open(&think_key).hash(&mut h);
            for t in tools {
                let tool_key = format!("tool-{}", t.call.id);
                s.is_disclosure_open(&tool_key).hash(&mut h);
                s.is_tool_raw_mode(&t.call.id).hash(&mut h);
                s.is_payload_loading(&t.call.id).hash(&mut h);
            }
        }
    }
    h.finish()
}

fn render_timeline_entry(
    entry: &TimelineEntry,
    s: &ObeliskApp,
    search_query: &str,
    is_focused: bool,
    k: &Kit,
) -> El {
    match &entry.kind {
        TimelineEntryKind::Meta {
            message,
            badge_label,
            preview,
        } => {
            let disc_key = format!("meta-{}", message.uuid);
            let is_open = s.is_disclosure_open(&disc_key);
            let toggle_key = disc_key.clone();
            let badge = Badge::new(badge_label.clone())
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k);
            let body_text = message.text.as_deref().unwrap_or("");

            Collapsible::new(format!("SYSTEM · {preview}"), is_open)
                .key(disc_key)
                .control_size(ControlSize::Regular)
                .arrow_start()
                .arrow_always()
                .fill(k.c.layer_01)
                .header_fill(k.c.layer_01)
                .radius(k.radius.md)
                .title_with({
                    let preview_txt = preview.clone();
                    let muted = k.c.text_muted;
                    let faint = k.c.text_faint;
                    move |font, _| {
                        row()
                            .gap(8.0)
                            .center_y()
                            .shrink()
                            .min_w(0.0)
                            .child(text("SYSTEM").font(font).color(muted))
                            .child(
                                text(preview_txt)
                                    .font(font)
                                    .color(faint)
                                    .shrink()
                                    .min_w(0.0)
                                    .truncate(),
                            )
                    }
                })
                .trailing(badge)
                .on_toggle(move |s: &mut ObeliskApp| {
                    s.toggle_disclosure(&toggle_key);
                })
                .child(
                    col()
                        .w_full()
                        .padding(12.0)
                        .child(render_highlighted_markdown(
                            &format!("md-meta-{}", message.uuid),
                            body_text,
                            search_query,
                            k,
                        )),
                )
                .build(k)
                .border(1.0, k.c.border_weak)
        }
        TimelineEntryKind::Skill {
            call,
            skill_name,
            skill_args,
            skill_md,
            ..
        } => {
            let tok = obelisk_tokens(k.dark);
            let disc_key = format!("skill-{}", call.id);
            let is_open = s.is_disclosure_open(&disc_key);
            let toggle_key = disc_key.clone();

            let header_summary = match skill_args {
                Some(args) => format!("{skill_name} ({args})"),
                None => skill_name.clone(),
            };

            let badge = Badge::new("SKILL")
                .variant(BadgeVariant::Accent)
                .mono()
                .non_live()
                .build(k);

            let md_text = skill_md
                .as_deref()
                .or(call.input_json.as_deref())
                .unwrap_or("No SKILL.md instructions attached.");

            Collapsible::new(format!("Skill — {header_summary}"), is_open)
                .key(disc_key)
                .control_size(ControlSize::Regular)
                .arrow_start()
                .arrow_always()
                .fill(tok.skill_bg)
                .header_fill(tok.skill_bg)
                .radius(k.radius.md)
                .title_with({
                    let sname = skill_name.clone();
                    let sargs = skill_args.clone();
                    let fg = tok.skill_fg;
                    let muted = k.c.text_muted;
                    move |font, _| {
                        let mut r = row()
                            .gap(8.0)
                            .center_y()
                            .shrink()
                            .min_w(0.0)
                            .child(text(sname).font(font).color(fg));
                        if let Some(a) = sargs {
                            r = r.child(
                                text(a)
                                    .font(font)
                                    .color(muted)
                                    .shrink()
                                    .min_w(0.0)
                                    .truncate(),
                            );
                        }
                        r
                    }
                })
                .trailing(badge)
                .on_toggle(move |s: &mut ObeliskApp| {
                    s.toggle_disclosure(&toggle_key);
                })
                .child(
                    col()
                        .w_full()
                        .padding(12.0)
                        .child(render_highlighted_markdown(
                            &format!("md-skill-{}", call.id),
                            md_text,
                            search_query,
                            k,
                        )),
                )
                .build(k)
                .border(1.0, tok.skill_border)
        }
        TimelineEntryKind::StandaloneThinking { message, preview } => {
            let disc_key = format!("thinking-{}", message.uuid);
            let is_open = s.is_disclosure_open(&disc_key);
            let toggle_key = disc_key.clone();
            let body = message.text.as_deref().unwrap_or("");

            Collapsible::new(format!("THINKING — {preview}"), is_open)
                .key(disc_key)
                .control_size(ControlSize::Regular)
                .arrow_start()
                .arrow_always()
                .fill(k.c.layer_01)
                .header_fill(k.c.layer_02)
                .radius(k.radius.md)
                .on_toggle(move |s: &mut ObeliskApp| {
                    s.toggle_disclosure(&toggle_key);
                })
                .child(
                    col()
                        .w_full()
                        .padding(12.0)
                        .child(render_highlighted_markdown(
                            &format!("md-think-{}", message.uuid),
                            body,
                            search_query,
                            k,
                        )),
                )
                .build(k)
                .border(1.0, k.c.border_weak)
        }
        TimelineEntryKind::Message {
            message,
            role_kind,
            thinking_preview,
            tools,
        } => {
            let tok = obelisk_tokens(k.dark);
            let is_user = matches!(role_kind, MessageRoleKind::User);
            let (role_label, bubble_bg, bubble_border) = match role_kind {
                MessageRoleKind::User => ("YOU", tok.user_bubble_bg, tok.user_bubble_border),
                MessageRoleKind::Assistant => {
                    ("ASSISTANT", tok.asst_bubble_bg, tok.asst_bubble_border)
                }
                MessageRoleKind::Other(lbl) => (lbl.as_str(), k.c.layer_01, k.c.border_weak),
            };

            let border_color = if is_focused {
                tok.accent
            } else {
                bubble_border
            };
            let border_w = if is_focused { 2.0 } else { 1.0 };

            let mut header = row().w_full().flex_wrap().gap(8.0).center_y().child(
                text(role_label.to_owned())
                    .font(k.ty.small_medium)
                    .color(if is_user {
                        tok.accent_bright
                    } else {
                        k.c.text_strong
                    }),
            );

            if let Some(model) = message.model.as_deref().filter(|m| !m.is_empty()) {
                header = header.child(
                    Badge::new(model.to_owned())
                        .variant(BadgeVariant::Neutral)
                        .mono()
                        .non_live()
                        .build(k),
                );
            }

            if message.input_tokens.is_some() || message.output_tokens.is_some() {
                let inp = message.input_tokens.unwrap_or(0);
                let out = message.output_tokens.unwrap_or(0);
                header = header.child(
                    Badge::new(format!("in {inp} · out {out}"))
                        .variant(BadgeVariant::Subtle)
                        .mono()
                        .non_live()
                        .build(k),
                );
            }

            if let Some(dur) = message.turn_duration_ms.filter(|&d| d > 0) {
                header = header.child(
                    Badge::new(format_duration_ms(dur))
                        .variant(BadgeVariant::Subtle)
                        .mono()
                        .non_live()
                        .build(k),
                );
            }

            header = header.child(spacer());

            let clock = format_clock_time(message.timestamp.as_deref());
            if !clock.is_empty() {
                header = header.child(text(clock).font(k.ty.mono).color(k.c.text_faint));
            }

            let copy_payload = message
                .text
                .as_deref()
                .filter(|t| !t.is_empty())
                .or(message.thinking.as_deref())
                .unwrap_or("")
                .to_owned();
            if !copy_payload.is_empty() {
                let copy_key = format!("btn-copy-msg-{}", message.uuid);
                header = header.child(
                    IconButton::new(&icons::COPY)
                        .control_size(ControlSize::Small)
                        .variant(IconButtonVariant::GhostMuted)
                        .help("Copy message markdown")
                        .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                            tx.copy(&copy_payload);
                        })
                        .build(k)
                        .key(copy_key),
                );
            }

            let mut card = col()
                .w_full()
                .padding(14.0)
                .gap(10.0)
                .radius(k.radius.lg)
                .fill(bubble_bg)
                .border(border_w, border_color)
                .child(header);

            // Attached Thinking disclosure (`thinking-{msg.uuid}`)
            if let (Some(thinking_text), Some(preview)) = (
                message.thinking.as_deref().filter(|t| !t.trim().is_empty()),
                thinking_preview,
            ) {
                let disc_key = format!("thinking-{}", message.uuid);
                let is_open = s.is_disclosure_open(&disc_key);
                let toggle_key = disc_key.clone();

                card = card.child(
                    Collapsible::new(format!("Thinking — {preview}"), is_open)
                        .key(disc_key)
                        .control_size(ControlSize::Small)
                        .arrow_start()
                        .arrow_always()
                        .fill(k.c.bg_deep)
                        .header_fill(k.c.layer_02)
                        .radius(k.radius.sm)
                        .title_with({
                            let prev = preview.clone();
                            let muted = k.c.text_muted;
                            let faint = k.c.text_faint;
                            move |font, _| {
                                row()
                                    .gap(6.0)
                                    .center_y()
                                    .shrink()
                                    .min_w(0.0)
                                    .child(text("Thinking").font(font).color(muted))
                                    .child(
                                        text(prev)
                                            .font(font)
                                            .color(faint)
                                            .shrink()
                                            .min_w(0.0)
                                            .truncate(),
                                    )
                            }
                        })
                        .on_toggle(move |s: &mut ObeliskApp| {
                            s.toggle_disclosure(&toggle_key);
                        })
                        .child(
                            col()
                                .w_full()
                                .padding(10.0)
                                .child(render_highlighted_markdown(
                                    &format!("md-thinking-{}", message.uuid),
                                    thinking_text,
                                    search_query,
                                    k,
                                )),
                        )
                        .build(k)
                        .border(1.0, k.c.border_weak),
                );
            }

            // Primary GFM Markdown body
            if let Some(body) = message.text.as_deref().filter(|t| !t.trim().is_empty()) {
                card = card.child(render_highlighted_markdown(
                    &format!("md-{}", message.uuid),
                    body,
                    search_query,
                    k,
                ));
            }

            // Attached Tool Calls (+ Subagents & Workflows)
            if !tools.is_empty() {
                let mut tools_col = col().w_full().gap(8.0);
                for prep in tools {
                    tools_col = tools_col.child(render_tool_call_block(prep, s, k));
                }
                card = card.child(tools_col);
            }

            card
        }
    }
}

fn render_tool_call_block(prep: &PreparedToolCall, s: &ObeliskApp, k: &Kit) -> El {
    let call = &prep.call;
    let disc_key = format!("tool-{}", call.id);
    let is_open = s.is_disclosure_open(&disc_key);
    let is_raw = s.is_tool_raw_mode(&call.id);
    let is_loading_full = s.is_payload_loading(&call.id);

    let status_badge = if prep.has_error {
        Badge::new("error")
            .variant(BadgeVariant::Danger)
            .mono()
            .non_live()
            .build(k)
    } else if call.result.is_some() {
        Badge::new("ok")
            .variant(BadgeVariant::Success)
            .mono()
            .non_live()
            .build(k)
    } else {
        Badge::new("call")
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k)
    };

    let raw_btn_id = call.id.clone();
    let raw_btn = Button::new("{ } Raw")
        .control_size(ControlSize::Mini)
        .variant(if is_raw {
            ButtonVariant::Contrast
        } else {
            ButtonVariant::GhostMuted
        })
        .pressed(is_raw)
        .on_press(move |s: &mut ObeliskApp| {
            s.toggle_tool_raw_mode(&raw_btn_id);
        })
        .build(k)
        .key(format!("tool-raw-{}", call.id));

    let is_truncated =
        call.is_truncated_preview || call.result.as_ref().is_some_and(|r| r.is_truncated_preview);

    let mut trailing = row().gap(6.0).center_y();
    if is_truncated {
        let total_bytes =
            call.input_total_bytes + call.result.as_ref().map_or(0, |r| r.content_total_bytes);
        let load_call_id = call.id.clone();
        let need_input = call.is_truncated_preview;
        let need_result = call.result.as_ref().is_some_and(|r| r.is_truncated_preview);
        trailing = trailing.child(
            Button::new(if is_loading_full {
                "Loading…".to_owned()
            } else {
                format!("Load full payload ({})", format_bytes(total_bytes as u64))
            })
            .control_size(ControlSize::Mini)
            .variant(ButtonVariant::Outline)
            .disabled(is_loading_full)
            .on_press(move |s: &mut ObeliskApp| {
                s.request_full_tool_payload(&load_call_id, need_input, need_result);
            })
            .build(k)
            .key(format!("tool-load-full-{}", call.id)),
        );
    }
    trailing = trailing.child(raw_btn).child(status_badge);

    let toggle_key = disc_key.clone();
    let header_border = if prep.has_error {
        k.c.danger.border
    } else {
        k.c.border_weak
    };

    let collapsible = Collapsible::new(format!("{} — {}", call.name, prep.arg_preview), is_open)
        .key(disc_key)
        .control_size(ControlSize::Regular)
        .arrow_start()
        .arrow_always()
        .fill(k.c.layer_01)
        .header_fill(k.c.layer_02)
        .radius(k.radius.md)
        .title_with({
            let name = call.name.clone();
            let summary = prep.arg_preview.clone();
            let name_color = if prep.has_error {
                k.c.danger.fg
            } else {
                k.c.text_strong
            };
            let muted = k.c.text_muted;
            move |_, _| {
                row()
                    .gap(8.0)
                    .center_y()
                    .shrink()
                    .min_w(0.0)
                    .child(
                        text(name)
                            .font(rune::TextStyle::new(12.0, 500.0).mono().lh(18.0))
                            .color(name_color),
                    )
                    .child(
                        text(summary)
                            .font(rune::TextStyle::new(12.0, 400.0).mono().lh(18.0))
                            .color(muted)
                            .shrink()
                            .min_w(0.0)
                            .truncate(),
                    )
            }
        })
        .trailing(trailing)
        .on_toggle(move |s: &mut ObeliskApp| {
            s.toggle_disclosure(&toggle_key);
        })
        .child(
            col()
                .w_full()
                .padding(12.0)
                .gap(8.0)
                .child(render_expanded_tool_payload(prep, is_raw, k)),
        )
        .build(k)
        .border(1.0, header_border);

    let mut wrapper = col().w_full().gap(6.0).child(collapsible);

    if let Some(sa) = &call.subagent {
        wrapper = wrapper.child(render_subagent_card(sa, k));
    }

    if let Some(wf) = &call.workflow {
        wrapper = wrapper.child(render_workflow_card(wf, k));
    }

    wrapper
}

fn render_expanded_tool_payload(prep: &PreparedToolCall, is_raw: bool, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let call = &prep.call;

    if is_raw {
        let mut raw_col = col().w_full().gap(8.0);
        if !prep.pretty_raw_input.is_empty() {
            raw_col = raw_col
                .child(
                    text("Input JSON")
                        .font(k.ty.small_medium)
                        .color(k.c.text_muted),
                )
                .child(
                    CodeView::new(prep.pretty_raw_input.as_str())
                        .language("json")
                        .line_numbers(true)
                        .wrap(true)
                        .selectable(true)
                        .build(k),
                );
        }
        if let Some(res) = &call.result
            && let Some(content) = res.content.as_deref().filter(|c| !c.is_empty())
        {
            raw_col = raw_col
                .child(
                    text("Raw Output")
                        .font(k.ty.small_medium)
                        .color(if prep.has_error {
                            k.c.danger.fg
                        } else {
                            k.c.text_muted
                        }),
                )
                .child(render_terminal_output_box(content, prep.has_error, k));
        }
        return raw_col;
    }

    match &prep.kind {
        PreparedToolKind::Diff { files } => {
            let mut out = col().w_full().gap(8.0).child(render_file_diffs(files, k));
            if let Some(res) = &call.result
                && let Some(content) = res.content.as_deref().filter(|c| !c.trim().is_empty())
                && prep.has_error
            {
                out = out.child(render_terminal_output_box(content, true, k));
            }
            out
        }
        PreparedToolKind::Terminal {
            command,
            description,
        } => {
            let mut term = col()
                .w_full()
                .radius(k.radius.sm)
                .border(
                    1.0,
                    if prep.has_error {
                        k.c.danger.border
                    } else {
                        k.c.border_muted
                    },
                )
                .fill(tok.code_bg)
                .padding(10.0)
                .gap(6.0);

            if let Some(desc) = description {
                term = term.child(
                    text(desc.clone())
                        .font(k.ty.text_xsmall)
                        .color(k.c.text_muted)
                        .w_full()
                        .wrap_anywhere(),
                );
            }

            term = term.child(
                row()
                    .w_full()
                    .gap(6.0)
                    .child(text("$").font(k.ty.mono).color(k.c.success.fg))
                    .child(
                        text(command.clone())
                            .font(k.ty.mono)
                            .color(k.c.text_strong)
                            .selectable(true)
                            .shrink()
                            .min_w(0.0)
                            .wrap_anywhere(),
                    ),
            );

            if let Some(res) = &call.result
                && let Some(output) = res.content.as_deref().filter(|c| !c.is_empty())
            {
                let out_fg = if prep.has_error {
                    k.c.danger.fg
                } else {
                    k.c.text_base
                };
                let out_bg = if prep.has_error {
                    k.c.danger.bg
                } else {
                    k.c.layer_01
                };
                term = term.child(
                    col()
                        .w_full()
                        .padding(8.0)
                        .radius(k.radius.xs)
                        .fill(out_bg)
                        .child(
                            text(output.to_owned())
                                .font(k.ty.mono)
                                .color(out_fg)
                                .selectable(true)
                                .w_full()
                                .wrap_anywhere(),
                        ),
                );
            }

            term
        }
        PreparedToolKind::FileCode {
            path,
            code,
            language,
        } => col()
            .w_full()
            .gap(6.0)
            .child(
                row()
                    .w_full()
                    .gap(6.0)
                    .center_y()
                    .child(
                        Badge::new(*language)
                            .variant(BadgeVariant::Subtle)
                            .mono()
                            .non_live()
                            .build(k),
                    )
                    .child(
                        text(path.clone())
                            .font(k.ty.mono)
                            .color(k.c.text_muted)
                            .shrink()
                            .min_w(0.0)
                            .truncate_middle(),
                    ),
            )
            .child(
                CodeView::new(code.as_str())
                    .language(*language)
                    .line_numbers(true)
                    .wrap(true)
                    .selectable(true)
                    .build(k),
            ),
        PreparedToolKind::Generic => {
            let mut out = col().w_full().gap(8.0);
            if !prep.pretty_raw_input.is_empty() {
                out = out.child(
                    CodeView::new(prep.pretty_raw_input.as_str())
                        .language("json")
                        .line_numbers(false)
                        .wrap(true)
                        .selectable(true)
                        .build(k),
                );
            }
            if let Some(res) = &call.result
                && let Some(content) = res.content.as_deref().filter(|c| !c.is_empty())
            {
                out = out.child(render_terminal_output_box(content, prep.has_error, k));
            }
            out
        }
    }
}

fn render_terminal_output_box(content: &str, is_error: bool, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let bg = if is_error { k.c.danger.bg } else { tok.code_bg };
    let fg = if is_error {
        k.c.danger.fg
    } else {
        k.c.text_base
    };
    let border = if is_error {
        k.c.danger.border
    } else {
        k.c.border_weak
    };

    col()
        .w_full()
        .padding(10.0)
        .radius(k.radius.sm)
        .fill(bg)
        .border(1.0, border)
        .child(
            text(content.to_owned())
                .font(k.ty.mono)
                .color(fg)
                .selectable(true)
                .w_full()
                .wrap_anywhere(),
        )
}

fn render_subagent_card(sa: &SubagentRow, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let agent_type = sa
        .agent_type
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or("subagent");
    let desc = sa
        .description
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or(&sa.agent_id);

    let mut stats = row()
        .flex_wrap()
        .gap(6.0)
        .center_y()
        .child(
            Badge::new(agent_type.to_owned())
                .variant(BadgeVariant::Warning)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("{} msgs", sa.message_count))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );

    if let Some(dur) = sa.duration_ms.filter(|&d| d > 0) {
        stats = stats.child(
            Badge::new(format_duration_ms(dur))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );
    }

    if let Some(tokens) = sa.total_tokens {
        stats = stats.child(
            Badge::new(format!("{tokens} tok"))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );
    }

    let agent_id = sa.agent_id.clone();
    let agent_label = format!("{agent_type}: {desc}");
    let btn_key = format!("btn-subagent-{}", sa.agent_id);

    col()
        .w_full()
        .px(12.0)
        .py(10.0)
        .gap(8.0)
        .radius(k.radius.md)
        .fill(tok.workflow_bg)
        .border(1.0, tok.workflow_border)
        .child(
            row()
                .w_full()
                .flex_wrap()
                .gap(8.0)
                .center_y()
                .justify_between()
                .child(
                    text(desc.to_owned())
                        .font(k.ty.ui_medium)
                        .color(tok.workflow_fg)
                        .shrink()
                        .min_w(0.0)
                        .truncate(),
                )
                .child(
                    Button::new("Inspect Subagent Transcript")
                        .control_size(ControlSize::Small)
                        .variant(ButtonVariant::Contrast)
                        .on_press(move |s: &mut ObeliskApp, tx: &mut Tx| {
                            s.inspect_subagent(&agent_id, &agent_label, tx);
                        })
                        .build(k)
                        .key(btn_key),
                ),
        )
        .child(stats)
}

fn render_workflow_card(wf: &WorkflowRow, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let wf_name = wf
        .workflow_name
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or(&wf.run_id);
    let status = wf
        .status
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or("recorded");

    let mut header = row()
        .w_full()
        .flex_wrap()
        .gap(8.0)
        .center_y()
        .child(
            Badge::new("WORKFLOW")
                .variant(BadgeVariant::Warning)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            text(wf_name.to_owned())
                .font(k.ty.ui_medium)
                .color(k.c.text_strong)
                .shrink()
                .min_w(0.0)
                .truncate(),
        )
        .child(
            Badge::new(status.to_owned())
                .variant(if status == "complete" || status == "ok" {
                    BadgeVariant::Success
                } else {
                    BadgeVariant::Neutral
                })
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("{} agents", wf.agent_count.max(wf.agents.len())))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );

    if let Some(dur) = wf.duration_ms.filter(|&d| d > 0) {
        header = header.child(
            Badge::new(format_duration_ms(dur))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );
    }

    if let Some(toks) = wf.total_tokens {
        header = header.child(
            Badge::new(format!("{toks} tok"))
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        );
    }

    let mut card = col()
        .w_full()
        .padding(12.0)
        .gap(8.0)
        .radius(k.radius.md)
        .fill(tok.workflow_bg)
        .border(1.0, tok.workflow_border)
        .child(header);

    for agent in &wf.agents {
        let aid = agent.agent_id.clone();
        let display_label = agent
            .label
            .as_deref()
            .or(agent.description.as_deref())
            .or(agent.agent_type.as_deref())
            .unwrap_or(&agent.agent_id)
            .to_owned();
        let nav_label = display_label.clone();

        let mut agent_row = row()
            .key(format!("btn-workflow-agent-{}", agent.agent_id))
            .w_full()
            .flex_wrap()
            .px(10.0)
            .py(6.0)
            .gap(6.0)
            .center_y()
            .radius(k.radius.sm)
            .fill(k.c.layer_01)
            .hover_fill(k.c.hover)
            .border(1.0, k.c.border_weak)
            .cursor(Cursor::Pointer)
            .on_press(move |s: &mut ObeliskApp, tx: &mut Tx| {
                s.inspect_subagent(&aid, &nav_label, tx);
            })
            .child(
                text(display_label)
                    .font(k.ty.text_small_medium)
                    .color(k.c.text_base)
                    .shrink()
                    .min_w(0.0)
                    .truncate(),
            );

        if let Some(phase) = agent.phase.as_deref().filter(|p| !p.is_empty()) {
            agent_row = agent_row.child(
                Badge::new(phase.to_owned())
                    .variant(BadgeVariant::Accent)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }
        if let Some(model) = agent.model.as_deref().filter(|m| !m.is_empty()) {
            agent_row = agent_row.child(
                Badge::new(model.to_owned())
                    .variant(BadgeVariant::Neutral)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }
        if let Some(state) = agent.state.as_deref().filter(|st| !st.is_empty()) {
            agent_row = agent_row.child(
                Badge::new(state.to_owned())
                    .variant(BadgeVariant::Subtle)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }
        if let Some(toks) = agent.tokens {
            agent_row = agent_row.child(
                text(format!("{toks} tok"))
                    .font(k.ty.mono)
                    .color(k.c.text_faint),
            );
        }

        card = card.child(agent_row);
    }

    card
}

fn render_highlighted_markdown(key: &str, content: &str, search_query: &str, k: &Kit) -> El {
    let mut md = Markdown::new(content)
        .key(key.to_owned())
        .selectable(true)
        .wrap_anywhere(true)
        .scroll_wide(true)
        .on_link_tx(|_: &mut ObeliskApp, url: &str, tx: &mut Tx| {
            let _ = tx.open_url(url);
        });

    let q = search_query.trim();
    if !q.is_empty() {
        let ranges = markdown::find(content, q, Case::Insensitive);
        if !ranges.is_empty() {
            md = md.highlights(ranges);
        }
    }

    md.build(k)
}
