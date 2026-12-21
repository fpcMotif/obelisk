// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::BTreeSet;
use std::path::PathBuf;

use gpui::{
    AnyElement, Context, ElementId, FontWeight, SharedString, div, prelude::*, px, rgb,
    uniform_list,
};
use obelisk_store::{MemoryBodySource, MemoryRecord};

use crate::app_view::AppView;
use crate::timeline_view::render_markdown_blocks;
use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_HOVER, BG_PANEL, BG_SELECTED,
    BORDER_HAIRLINE, DIFF_ADD_BG, DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED, FG_PRIMARY,
    FG_SUBTLE, WARNING_BG, WARNING_FG, format_timestamp_short, mono_font_family,
};

pub fn body_source_label(source: MemoryBodySource) -> &'static str {
    match source {
        MemoryBodySource::InlineColumn => "Inline SQL",
        MemoryBodySource::LocalFile => "Local Markdown",
        MemoryBodySource::SummaryFallback => "Summary Fallback",
    }
}

impl AppView {
    pub fn render_memories_tab(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let show_archived = self.memories_show_archived;
        let active_count = self.active_memories_count;
        let archived_count = self.archived_memories_count;
        let filtered_count = self.filtered_memories.len();
        let active_proj = self.memories_project_filter.clone();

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

        let selected_memory = self
            .selected_memory_id
            .as_deref()
            .and_then(|sel| self.filtered_memories.iter().find(|m| m.id == sel).cloned())
            .or_else(|| self.filtered_memories.first().cloned());

        div()
            .flex()
            .flex_row()
            .flex_1()
            .w_full()
            .overflow_hidden()
            // Left: Virtualized Memories List
            .child(
                div()
                    .flex()
                    .flex_col()
                    .w(px(370.))
                    .flex_shrink_0()
                    .h_full()
                    .bg(rgb(BG_PANEL))
                    .border_r_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_2()
                            .p_2p5()
                            .border_b_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .child(self.memories_search_input.clone())
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .justify_between()
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_1()
                                            .p(px(2.))
                                            .rounded_md()
                                            .bg(rgb(BG_APP))
                                            .border_1()
                                            .border_color(rgb(BORDER_HAIRLINE))
                                            .child(
                                                div()
                                                    .id("mem-toggle-active")
                                                    .px_2()
                                                    .py(px(2.))
                                                    .rounded_sm()
                                                    .cursor_pointer()
                                                    .bg(if !show_archived {
                                                        rgb(BG_SELECTED)
                                                    } else {
                                                        rgb(BG_APP)
                                                    })
                                                    .text_size(px(11.))
                                                    .text_color(if !show_archived {
                                                        rgb(FG_PRIMARY)
                                                    } else {
                                                        rgb(FG_MUTED)
                                                    })
                                                    .on_click(cx.listener(|this, _, _, cx| {
                                                        this.memories_show_archived = false;
                                                        this.recompute_filtered_memories();
                                                        cx.notify();
                                                    }))
                                                    .child(format!("Active ({active_count})")),
                                            )
                                            .child(
                                                div()
                                                    .id("mem-toggle-archived")
                                                    .px_2()
                                                    .py(px(2.))
                                                    .rounded_sm()
                                                    .cursor_pointer()
                                                    .bg(if show_archived {
                                                        rgb(BG_SELECTED)
                                                    } else {
                                                        rgb(BG_APP)
                                                    })
                                                    .text_size(px(11.))
                                                    .text_color(if show_archived {
                                                        rgb(FG_PRIMARY)
                                                    } else {
                                                        rgb(FG_MUTED)
                                                    })
                                                    .on_click(cx.listener(|this, _, _, cx| {
                                                        this.memories_show_archived = true;
                                                        this.recompute_filtered_memories();
                                                        cx.notify();
                                                    }))
                                                    .child(format!("Archived ({archived_count})")),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .text_size(px(11.))
                                            .text_color(rgb(FG_SUBTLE))
                                            .child(format!("{filtered_count} shown")),
                                    ),
                            )
                            .when(!distinct_projects.is_empty(), |el| {
                                el.child(
                                    div()
                                        .id("mem-project-pills")
                                        .flex()
                                        .flex_row()
                                        .overflow_x_scroll()
                                        .gap_1()
                                        .pb(px(2.))
                                        .child(Self::render_mem_project_pill(
                                            "mem-proj-all",
                                            "All Projects",
                                            active_proj.is_none(),
                                            cx.listener(|this, _, _, cx| {
                                                this.memories_project_filter = None;
                                                this.recompute_filtered_memories();
                                                cx.notify();
                                            }),
                                        ))
                                        .children(distinct_projects.into_iter().enumerate().map(
                                            |(idx, proj)| {
                                                let is_sel =
                                                    active_proj.as_deref() == Some(proj.as_str());
                                                let click_proj = proj.clone();
                                                Self::render_mem_project_pill(
                                                    format!("mem-proj-{idx}"),
                                                    proj,
                                                    is_sel,
                                                    cx.listener(move |this, _, _, cx| {
                                                        this.memories_project_filter =
                                                            Some(click_proj.clone());
                                                        this.recompute_filtered_memories();
                                                        cx.notify();
                                                    }),
                                                )
                                            },
                                        )),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex_1()
                            .overflow_hidden()
                            .child(if filtered_count == 0 {
                                div()
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .size_full()
                                    .p_4()
                                    .text_size(px(12.))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(if show_archived {
                                        "No archived memories match current filters."
                                    } else {
                                        "No active durable memories indexed."
                                    })
                                    .into_any_element()
                            } else {
                                uniform_list(
                                    "memories-list",
                                    filtered_count,
                                    cx.processor(|this, range: std::ops::Range<usize>, _window, cx| {
                                        let mut rows = Vec::with_capacity(range.len());
                                        for ix in range {
                                            if let Some(mem) =
                                                this.filtered_memories.get(ix).cloned()
                                            {
                                                let is_selected =
                                                    this.selected_memory_id.as_deref()
                                                        == Some(mem.id.as_str());
                                                rows.push(Self::render_memory_list_row(
                                                    ix,
                                                    mem,
                                                    is_selected,
                                                    cx,
                                                ));
                                            }
                                        }
                                        rows
                                    }),
                                )
                                .size_full()
                                .into_any_element()
                            }),
                    ),
            )
            // Right: Sync-Ready Memory Detail & Markdown Reader
            .child(self.render_memory_detail_pane(selected_memory, cx))
    }

    fn render_mem_project_pill(
        id: impl Into<SharedString>,
        label: impl Into<SharedString>,
        selected: bool,
        on_click: impl Fn(&gpui::ClickEvent, &mut gpui::Window, &mut gpui::App) + 'static,
    ) -> impl IntoElement {
        div()
            .id(ElementId::Name(id.into()))
            .flex_shrink_0()
            .px_2()
            .py(px(1.5))
            .rounded_sm()
            .cursor_pointer()
            .bg(if selected {
                rgb(ACCENT_SOFT_BG)
            } else {
                rgb(BG_CARD)
            })
            .border_1()
            .border_color(if selected {
                rgb(ACCENT)
            } else {
                rgb(BORDER_HAIRLINE)
            })
            .when(!selected, |el| el.hover(|s| s.bg(rgb(BG_HOVER))))
            .text_size(px(10.5))
            .text_color(if selected {
                rgb(FG_PRIMARY)
            } else {
                rgb(FG_MUTED)
            })
            .on_click(on_click)
            .child(label.into())
    }

    fn render_memory_list_row(
        ix: usize,
        mem: MemoryRecord,
        is_selected: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let mem_id = mem.id.clone();
        let title = mem
            .summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or_else(|| mem.body.lines().find(|l| !l.trim().is_empty()))
            .unwrap_or(&mem.id)
            .trim_start_matches('#')
            .trim()
            .to_string();
        let project = mem
            .project
            .clone()
            .unwrap_or_else(|| "unscoped".to_string());
        let src_badge = body_source_label(mem.body_source);
        let updated = format_timestamp_short(Some(&mem.updated_at));
        let archived = mem.is_archived();

        div()
            .id(ElementId::NamedInteger("memory-row".into(), ix as u64))
            .flex()
            .flex_col()
            .justify_center()
            .gap_1()
            .w_full()
            .h(px(64.))
            .px_3()
            .py_1p5()
            .cursor_pointer()
            .bg(if is_selected {
                rgb(BG_SELECTED)
            } else {
                rgb(BG_PANEL)
            })
            .when(!is_selected, |el| el.hover(|s| s.bg(rgb(BG_HOVER))))
            .border_b_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.selected_memory_id = Some(mem_id.clone());
                cx.notify();
            }))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        div()
                            .flex_1()
                            .truncate()
                            .text_size(px(12.5))
                            .font_weight(if is_selected {
                                FontWeight::SEMIBOLD
                            } else {
                                FontWeight::MEDIUM
                            })
                            .text_color(rgb(FG_PRIMARY))
                            .child(title),
                    )
                    .child(
                        div()
                            .flex_shrink_0()
                            .text_size(px(10.))
                            .text_color(rgb(FG_SUBTLE))
                            .child(updated),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_1p5()
                    .child(
                        div()
                            .px_1p5()
                            .rounded_xs()
                            .bg(if archived {
                                rgb(DIFF_DEL_BG)
                            } else {
                                rgb(BG_CARD)
                            })
                            .text_size(px(10.))
                            .text_color(if archived {
                                rgb(DIFF_DEL_FG)
                            } else {
                                rgb(ACCENT)
                            })
                            .child(if archived { "Archived" } else { src_badge }),
                    )
                    .child(
                        div()
                            .max_w(px(180.))
                            .truncate()
                            .text_size(px(11.))
                            .text_color(rgb(FG_MUTED))
                            .child(project),
                    ),
            )
            .into_any_element()
    }

    fn render_memory_detail_pane(
        &self,
        memory_opt: Option<MemoryRecord>,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let Some(mem) = memory_opt else {
            return div()
                .flex()
                .flex_1()
                .h_full()
                .items_center()
                .justify_center()
                .bg(rgb(BG_APP))
                .text_size(px(13.))
                .text_color(rgb(FG_SUBTLE))
                .child("Select a memory record to inspect sync contract metadata and provenance")
                .into_any_element();
        };

        let mono = mono_font_family();
        let archived = mem.is_archived();
        let source_label = body_source_label(mem.body_source);
        let source_badge_colors = match mem.body_source {
            MemoryBodySource::InlineColumn => (ACCENT_SOFT_BG, ACCENT),
            MemoryBodySource::LocalFile => (DIFF_ADD_BG, DIFF_ADD_FG),
            MemoryBodySource::SummaryFallback => (WARNING_BG, WARNING_FG),
        };

        let title = mem
            .summary
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&mem.id)
            .to_string();

        let open_session_target = mem
            .session_id
            .clone()
            .filter(|s| !s.is_empty())
            .map(|sid| (sid, mem.message_start.clone()));
        let reveal_md_path = mem
            .path
            .as_ref()
            .filter(|p| !p.is_empty())
            .map(PathBuf::from);

        let deleted_value = match (&mem.deleted_at, &mem.deleted_reason) {
            (Some(ts), Some(reason)) if !reason.is_empty() => format!("{ts} ({reason})"),
            (Some(ts), _) => ts.clone(),
            (None, _) => "None (Active)".to_string(),
        };

        let metadata_rows: Vec<(&str, String)> = vec![
            ("id", mem.id.clone()),
            ("body_source", source_label.to_string()),
            ("updated_at", mem.updated_at.clone()),
            (
                "created_at",
                mem.created_at.clone().unwrap_or_else(|| "—".to_string()),
            ),
            ("deleted_at", deleted_value),
            ("content_hash", mem.content_hash.clone()),
            (
                "project",
                mem.project.clone().unwrap_or_else(|| "—".to_string()),
            ),
            (
                "source_session",
                mem.session_title
                    .clone()
                    .or(mem.session_id.clone())
                    .unwrap_or_else(|| "—".to_string()),
            ),
        ];

        div()
            .id("memory-detail-scroll")
            .flex()
            .flex_col()
            .flex_1()
            .h_full()
            .overflow_y_scroll()
            .bg(rgb(BG_APP))
            .p_5()
            .gap_4()
            // Header + contract badges + provenance actions
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_3()
                    .p_4()
                    .rounded_lg()
                    .bg(rgb(BG_PANEL))
                    .border_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_start()
                            .justify_between()
                            .gap_3()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_1p5()
                                    .flex_1()
                                    .child(
                                        div()
                                            .flex()
                                            .flex_row()
                                            .items_center()
                                            .gap_2()
                                            .child(
                                                div()
                                                    .px_2()
                                                    .py(px(1.5))
                                                    .rounded_sm()
                                                    .bg(if archived {
                                                        rgb(DIFF_DEL_BG)
                                                    } else {
                                                        rgb(DIFF_ADD_BG)
                                                    })
                                                    .text_size(px(10.5))
                                                    .font_weight(FontWeight::SEMIBOLD)
                                                    .text_color(if archived {
                                                        rgb(DIFF_DEL_FG)
                                                    } else {
                                                        rgb(DIFF_ADD_FG)
                                                    })
                                                    .child(if archived {
                                                        "Archived Tombstone"
                                                    } else {
                                                        "Active Durable Memory"
                                                    }),
                                            )
                                            .child(
                                                div()
                                                    .px_2()
                                                    .py(px(1.5))
                                                    .rounded_sm()
                                                    .bg(rgb(source_badge_colors.0))
                                                    .text_size(px(10.5))
                                                    .font_weight(FontWeight::MEDIUM)
                                                    .text_color(rgb(source_badge_colors.1))
                                                    .child(source_label),
                                            ),
                                    )
                                    .child(
                                        div()
                                            .text_size(px(15.))
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_color(rgb(FG_PRIMARY))
                                            .child(title),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .flex_shrink_0()
                                    .when_some(open_session_target, |el, (sid, msg_start)| {
                                        el.child(
                                            div()
                                                .id("mem-open-source-session")
                                                .px_2p5()
                                                .py_1p5()
                                                .rounded_md()
                                                .cursor_pointer()
                                                .bg(rgb(ACCENT_SOFT_BG))
                                                .border_1()
                                                .border_color(rgb(ACCENT))
                                                .hover(|s| s.bg(rgb(BG_SELECTED)))
                                                .text_size(px(11.5))
                                                .font_weight(FontWeight::MEDIUM)
                                                .text_color(rgb(FG_PRIMARY))
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    this.open_session_and_reveal_message(
                                                        &sid,
                                                        msg_start.as_deref(),
                                                        cx,
                                                    );
                                                }))
                                                .child("Open Source Session →"),
                                        )
                                    })
                                    .when_some(reveal_md_path, |el, path| {
                                        el.child(
                                            div()
                                                .id("mem-reveal-md-file")
                                                .px_2p5()
                                                .py_1p5()
                                                .rounded_md()
                                                .cursor_pointer()
                                                .bg(rgb(BG_CARD))
                                                .border_1()
                                                .border_color(rgb(BORDER_HAIRLINE))
                                                .hover(|s| s.bg(rgb(BG_HOVER)))
                                                .text_size(px(11.5))
                                                .text_color(rgb(FG_PRIMARY))
                                                .on_click(cx.listener(move |this, _, _, cx| {
                                                    this.reveal_filesystem_path(path.clone(), cx);
                                                }))
                                                .child("Reveal Markdown File"),
                                        )
                                    }),
                            ),
                    )
                    // Sync-ready metadata grid
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .p_3()
                            .rounded_md()
                            .bg(rgb(BG_CODE))
                            .border_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .children(metadata_rows.into_iter().map(|(label, val)| {
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_start()
                                    .gap_3()
                                    .py(px(2.))
                                    .font_family(mono)
                                    .text_size(px(11.))
                                    .child(
                                        div()
                                            .w(px(120.))
                                            .flex_shrink_0()
                                            .text_color(rgb(FG_SUBTLE))
                                            .child(label),
                                    )
                                    .child(div().flex_1().text_color(rgb(FG_PRIMARY)).child(val))
                            })),
                    ),
            )
            // Markdown Body Reader Card
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .p_4()
                    .rounded_lg()
                    .bg(rgb(BG_CARD))
                    .border_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(
                        div()
                            .pb_2()
                            .border_b_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .text_size(px(11.5))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(FG_MUTED))
                            .child("Durable Memory Body"),
                    )
                    .child(if mem.body.trim().is_empty() {
                        div()
                            .text_size(px(12.))
                            .text_color(rgb(FG_SUBTLE))
                            .child("(Empty memory body)")
                    } else {
                        render_markdown_blocks(&mem.body)
                    }),
            )
            .into_any_element()
    }
}
