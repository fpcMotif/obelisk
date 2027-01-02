// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::BTreeSet;
use std::path::Path;

use coffee::{Cursor, Node, Role, col, input, list, rgb, row, spacer};
use obelisk_store::{MemoryBodySource, MemoryRecord};

use crate::markdown::render_markdown_blocks;
use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_HOVER, BG_PANEL, BG_SELECTED,
    BORDER_HAIRLINE, DIFF_ADD_BG, DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED, FG_PRIMARY,
    FG_SUBTLE, WARNING_BG, WARNING_FG, format_timestamp_short,
};
use crate::ui::{
    action_button, badge, body_source_label, filter_pill, label, mono_label, pending, pill,
};
use crate::viewer::Viewer;

pub const MEMORY_H: f32 = 64.0;

impl Viewer {
    pub fn render_memories_tab(&self) -> Node {
        row()
            .key("memories")
            .grow()
            .min_h(0)
            .w_full()
            .clip()
            .child(self.render_memories_sidebar())
            .child(self.render_memory_detail_pane())
    }

    fn render_memories_sidebar(&self) -> Node {
        let show_archived = self.memories_show_archived;
        let filtered_count = self.filtered_memories.len();
        let active_proj = self.memories_project_filter.as_deref();

        let distinct_projects: Vec<String> = self
            .all_memories
            .iter()
            .filter(|m| m.is_archived() == show_archived)
            .filter_map(|m| m.project.clone())
            .filter(|p| !p.trim().is_empty())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .take(12)
            .collect();

        col()
            .w(370)
            .h_full()
            .shrink(0.0)
            .bg(rgb(BG_PANEL))
            .border_r(1, rgb(BORDER_HAIRLINE))
            .child(
                col()
                    .shrink(0.0)
                    .p(10)
                    .gap(8)
                    .border_b(1, rgb(BORDER_HAIRLINE))
                    .child(
                        input(&self.memories_query)
                            .key("memories-search")
                            .label("Search memories")
                            .placeholder("Search durable memories & markdown… (⌘F)")
                            .h(28)
                            .px(8)
                            .py(6)
                            .rounded(6)
                            .size(12)
                            .color(rgb(FG_PRIMARY))
                            .bg(rgb(BG_CARD))
                            .border(1, rgb(BORDER_HAIRLINE))
                            .on_change(|v: &mut Viewer, e, _| v.find_memories(e.text)),
                    )
                    .child(
                        row()
                            .gap(4)
                            .items_center()
                            .child(
                                pill(
                                    "mem-toggle-active",
                                    &format!("Active ({})", self.active_memories_count),
                                    !show_archived,
                                )
                                .on_click(|v: &mut Viewer, _, _| v.set_memories_archived(false)),
                            )
                            .child(
                                pill(
                                    "mem-toggle-archived",
                                    &format!("Archived ({})", self.archived_memories_count),
                                    show_archived,
                                )
                                .on_click(|v: &mut Viewer, _, _| v.set_memories_archived(true)),
                            )
                            .child(spacer())
                            .child(
                                label(format!("{filtered_count} shown"), 11.0, FG_SUBTLE)
                                    .key("mem-shown-count"),
                            ),
                    )
                    .when(!distinct_projects.is_empty(), |n| {
                        n.child(
                            row()
                                .key("mem-project-pills")
                                .w_full()
                                .min_w(0)
                                .scroll_x()
                                .gap(4)
                                .pb(2)
                                .child(
                                    filter_pill(
                                        "mem-proj-all",
                                        "All Projects",
                                        None,
                                        active_proj.is_none(),
                                    )
                                    .on_click(|v: &mut Viewer, _, _| v.set_memories_project(None)),
                                )
                                .children(distinct_projects.into_iter().enumerate().map(
                                    |(i, proj)| {
                                        let selected = active_proj == Some(proj.as_str());
                                        let key = format!("mem-proj-{i}");
                                        let click_proj = proj.clone();
                                        filter_pill(&key, &proj, None, selected).on_click(
                                            move |v: &mut Viewer, _, _| {
                                                v.set_memories_project(Some(click_proj.clone()));
                                            },
                                        )
                                    },
                                )),
                        )
                    }),
            )
            .child(col().grow().min_h(0).clip().child(if filtered_count == 0 {
                pending(
                    "mem-empty",
                    if show_archived {
                        "No archived memories match current filters."
                    } else {
                        "No active durable memories indexed."
                    },
                )
            } else {
                list(filtered_count)
                    .key("memories-list")
                    .grow()
                    .min_h(0)
                    .indicators()
                    .item_height(MEMORY_H)
                    .item(|v: &Viewer, i| match v.filtered_memories.get(i) {
                        Some(mem) => v.memory_row(mem),
                        None => row().h(MEMORY_H),
                    })
            }))
    }

    fn memory_row(&self, mem: &MemoryRecord) -> Node {
        let id = mem.id.clone();
        let selected = self.selected_memory_id.as_deref() == Some(id.as_str());
        let title = mem
            .summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or_else(|| mem.body.lines().find(|l| !l.trim().is_empty()))
            .unwrap_or(&mem.id)
            .trim_start_matches('#')
            .trim();
        let project = mem.project.as_deref().unwrap_or("unscoped");
        let updated = format_timestamp_short(Some(&mem.updated_at));
        let archived = mem.is_archived();
        let source_badge = if archived {
            badge("Archived", DIFF_DEL_BG, DIFF_DEL_FG)
        } else {
            badge(body_source_label(mem.body_source), BG_CARD, ACCENT)
        };

        col()
            .key(format!("mem-row-{id}"))
            .ax(Role::Row)
            .ax_selected(selected)
            .label(title)
            .w_full()
            .h(MEMORY_H)
            .px(12)
            .py(6)
            .gap(4)
            .justify_center()
            .cursor(Cursor::Pointer)
            .border_b(1, rgb(BORDER_HAIRLINE))
            .bg(rgb(if selected { BG_SELECTED } else { BG_PANEL }))
            .when(!selected, |n| n.hover(|s| s.bg(rgb(BG_HOVER))))
            .on_click(move |v: &mut Viewer, _, _| v.select_memory(&id))
            .child(
                row()
                    .w_full()
                    .items_center()
                    .justify_between()
                    .gap(8)
                    .child(
                        label(title, 12.5, FG_PRIMARY)
                            .when(selected, |n| n.weight(600))
                            .when(!selected, |n| n.medium())
                            .grow()
                            .min_w(0)
                            .truncate(),
                    )
                    .child(label(updated, 10.0, FG_SUBTLE).shrink(0.0)),
            )
            .child(
                row()
                    .w_full()
                    .items_center()
                    .gap(6)
                    .child(source_badge)
                    .child(label(project, 11.0, FG_MUTED).max_w(180).truncate()),
            )
    }

    fn render_memory_detail_pane(&self) -> Node {
        let selected_memory = self
            .selected_memory_id
            .as_deref()
            .and_then(|sel| self.filtered_memories.iter().find(|m| m.id == sel))
            .or_else(|| self.filtered_memories.first());

        let container = col()
            .key("memory-detail-scroll")
            .grow()
            .min_w(0)
            .h_full()
            .scroll_y()
            .indicators()
            .bg(rgb(BG_APP))
            .p(20)
            .gap(16);

        let Some(mem) = selected_memory else {
            return container.child(pending(
                "mem-no-selection",
                "Select a memory record to inspect sync contract metadata and provenance",
            ));
        };

        let archived = mem.is_archived();
        let source_label = body_source_label(mem.body_source);
        let (source_bg, source_fg) = match mem.body_source {
            MemoryBodySource::InlineColumn => (ACCENT_SOFT_BG, ACCENT),
            MemoryBodySource::LocalFile => (DIFF_ADD_BG, DIFF_ADD_FG),
            MemoryBodySource::SummaryFallback => (WARNING_BG, WARNING_FG),
        };
        let title = mem
            .summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&mem.id);

        let deleted_value = match (&mem.deleted_at, &mem.deleted_reason) {
            (Some(ts), Some(reason)) if !reason.is_empty() => format!("{ts} ({reason})"),
            (Some(ts), _) => ts.clone(),
            (None, _) => "None (Active)".to_owned(),
        };

        let metadata_rows: [(&str, String); 8] = [
            ("id", mem.id.clone()),
            ("body_source", source_label.to_owned()),
            ("updated_at", mem.updated_at.clone()),
            (
                "created_at",
                mem.created_at.clone().unwrap_or_else(|| "—".to_owned()),
            ),
            ("deleted_at", deleted_value),
            ("content_hash", mem.content_hash.clone()),
            (
                "project",
                mem.project.clone().unwrap_or_else(|| "—".to_owned()),
            ),
            (
                "source_session",
                mem.session_title
                    .clone()
                    .or_else(|| mem.session_id.clone())
                    .unwrap_or_else(|| "—".to_owned()),
            ),
        ];

        let mut actions = row().shrink(0.0).items_center().gap(8);
        if let Some(sid) = mem.session_id.as_ref().filter(|s| !s.is_empty()) {
            let sid = sid.clone();
            let msg_start = mem.message_start.clone();
            actions = actions.child(
                action_button("mem-open-source-session", "Open Source Session →", true).on_click(
                    move |v: &mut Viewer, _, _| {
                        v.open_session_and_reveal_message(&sid, msg_start.as_deref());
                    },
                ),
            );
        }
        if let Some(path) = mem.path.as_ref().filter(|p| !p.is_empty()) {
            let path = path.clone();
            actions = actions.child(
                action_button("mem-reveal-md-file", "Reveal Markdown File", false).on_click(
                    move |v: &mut Viewer, _, _| {
                        v.reveal_filesystem_path(Path::new(&path));
                    },
                ),
            );
        }

        container
            .child(
                col()
                    .shrink(0.0)
                    .w_full()
                    .p(16)
                    .gap(10)
                    .rounded(8)
                    .bg(rgb(BG_PANEL))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        row()
                            .w_full()
                            .items_start()
                            .justify_between()
                            .gap(12)
                            .child(
                                col()
                                    .grow()
                                    .min_w(0)
                                    .gap(6)
                                    .child(
                                        row()
                                            .wrap()
                                            .items_center()
                                            .gap(8)
                                            .child(badge(
                                                if archived {
                                                    "Archived Tombstone"
                                                } else {
                                                    "Active Durable Memory"
                                                },
                                                if archived { DIFF_DEL_BG } else { DIFF_ADD_BG },
                                                if archived { DIFF_DEL_FG } else { DIFF_ADD_FG },
                                            ))
                                            .child(badge(source_label, source_bg, source_fg)),
                                    )
                                    .child(label(title, 15.0, FG_PRIMARY).weight(600)),
                            )
                            .child(actions),
                    )
                    .child(
                        col()
                            .w_full()
                            .p(12)
                            .gap(6)
                            .rounded(6)
                            .bg(rgb(BG_CODE))
                            .border(1, rgb(BORDER_HAIRLINE))
                            .children(metadata_rows.into_iter().map(|(k, val)| {
                                row()
                                    .w_full()
                                    .items_start()
                                    .gap(12)
                                    .py(2)
                                    .child(mono_label(k, 11.0, FG_SUBTLE).w(120).shrink(0.0))
                                    .child(mono_label(val, 11.0, FG_PRIMARY).grow().min_w(0))
                            })),
                    ),
            )
            .child(
                col()
                    .shrink(0.0)
                    .w_full()
                    .p(16)
                    .gap(10)
                    .rounded(8)
                    .bg(rgb(BG_CARD))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        row()
                            .w_full()
                            .pb(8)
                            .border_b(1, rgb(BORDER_HAIRLINE))
                            .child(label("Durable Memory Body", 11.5, FG_MUTED).weight(600)),
                    )
                    .child(if mem.body.trim().is_empty() {
                        label("(Empty memory body)", 12.0, FG_SUBTLE)
                    } else {
                        render_markdown_blocks(&mem.body)
                    }),
            )
    }
}
