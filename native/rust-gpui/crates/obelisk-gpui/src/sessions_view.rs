// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use gpui::{
    AnyElement, Context, ElementId, FontWeight, SharedString, div, prelude::*, px, rgb,
    uniform_list,
};
use obelisk_store::{FtsMessageHit, SessionSummary, SourceFilter};

use crate::app_view::{AppView, CATALOGUE_PAGE_SIZE};
use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_HOVER, BG_PANEL, BG_SELECTED, BORDER_HAIRLINE,
    FG_MUTED, FG_PRIMARY, FG_SUBTLE, format_relative_age, format_timestamp_short,
    obelisk_age_color,
};

/// Splits an FTS5 snippet containing `«` and `»` markers into `(segment, is_highlighted)` pairs.
pub fn parse_fts_snippet_segments(snippet: &str) -> Vec<(String, bool)> {
    let mut out = Vec::new();
    let cleaned = snippet.replace(['\n', '\r', '\t'], " ");
    let mut rest = cleaned.as_str();
    while let Some(open_idx) = rest.find('«') {
        let before = &rest[..open_idx];
        if !before.is_empty() {
            out.push((before.to_string(), false));
        }
        let after_open = &rest[open_idx + '«'.len_utf8()..];
        if let Some(close_idx) = after_open.find('»') {
            let matched = &after_open[..close_idx];
            if !matched.is_empty() {
                out.push((matched.to_string(), true));
            }
            rest = &after_open[close_idx + '»'.len_utf8()..];
        } else {
            out.push((after_open.to_string(), true));
            rest = "";
            break;
        }
    }
    if !rest.is_empty() {
        out.push((rest.to_string(), false));
    }
    if out.is_empty() {
        out.push((cleaned, false));
    }
    out
}

impl AppView {
    pub fn render_sessions_sidebar(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let has_store = self.store.is_some();
        let has_query = !self.sessions_query_text.trim().is_empty();
        let total_rows = self.catalogue_total;
        let fts_count = self.fts_hits.len();
        let fts_collapsed = self.fts_panel_collapsed;
        let quiet_mode = self.quiet_mode;
        let titled_count = self.stats.titled_sessions;
        let quiet_count = self.stats.quiet_sessions;
        let active_source = self.source_filter.clone();
        let active_project = self.project_filter.clone();
        let sources = self.sources.clone();
        let top_projects: Vec<_> = self.projects.iter().take(12).cloned().collect();
        let build_running = self.build_in_progress;

        div()
            .flex()
            .flex_col()
            .w(px(370.))
            .flex_shrink_0()
            .h_full()
            .bg(rgb(BG_PANEL))
            .border_r_1()
            .border_color(rgb(BORDER_HAIRLINE))
            // Search & filter controls
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .p_2p5()
                    .border_b_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(self.sessions_search_input.clone())
                    // Normal vs Quiet toggle + count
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
                                            .id("toggle-normal-sessions")
                                            .px_2()
                                            .py(px(2.))
                                            .rounded_sm()
                                            .cursor_pointer()
                                            .bg(if !quiet_mode {
                                                rgb(BG_SELECTED)
                                            } else {
                                                rgb(BG_APP)
                                            })
                                            .text_size(px(11.))
                                            .text_color(if !quiet_mode {
                                                rgb(FG_PRIMARY)
                                            } else {
                                                rgb(FG_MUTED)
                                            })
                                            .on_click(cx.listener(|this, _, _, cx| {
                                                this.set_quiet_mode(false, cx);
                                            }))
                                            .child(format!("Normal ({titled_count})")),
                                    )
                                    .child(
                                        div()
                                            .id("toggle-quiet-sessions")
                                            .px_2()
                                            .py(px(2.))
                                            .rounded_sm()
                                            .cursor_pointer()
                                            .bg(if quiet_mode {
                                                rgb(BG_SELECTED)
                                            } else {
                                                rgb(BG_APP)
                                            })
                                            .text_size(px(11.))
                                            .text_color(if quiet_mode {
                                                rgb(FG_PRIMARY)
                                            } else {
                                                rgb(FG_MUTED)
                                            })
                                            .on_click(cx.listener(|this, _, _, cx| {
                                                this.set_quiet_mode(true, cx);
                                            }))
                                            .child(format!("Quiet ({quiet_count})")),
                                    ),
                            )
                            .child(
                                div()
                                    .text_size(px(11.))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(format!("{total_rows} shown")),
                            ),
                    )
                    // Source filter pills
                    .child(
                        div()
                            .id("source-filter-strip")
                            .flex()
                            .flex_row()
                            .flex_wrap()
                            .gap_1()
                            .child(Self::render_filter_pill(
                                "src-pill-all",
                                "all",
                                None,
                                active_source == SourceFilter::All,
                                cx.listener(|this, _, _, cx| {
                                    this.set_source_filter(SourceFilter::All, cx);
                                }),
                            ))
                            .children(sources.into_iter().map(|stat| {
                                let src_name = stat.source.clone();
                                let is_sel = match &active_source {
                                    SourceFilter::Specific(s) => s == &src_name,
                                    SourceFilter::DefaultClaude => src_name == "claude",
                                    SourceFilter::All => false,
                                };
                                let pill_id = format!("src-pill-{src_name}");
                                let click_src = src_name.clone();
                                Self::render_filter_pill(
                                    pill_id,
                                    src_name,
                                    Some(stat.session_count),
                                    is_sel,
                                    cx.listener(move |this, _, _, cx| {
                                        this.set_source_filter(
                                            SourceFilter::Specific(click_src.clone()),
                                            cx,
                                        );
                                    }),
                                )
                            })),
                    )
                    // Project filter pills
                    .when(!top_projects.is_empty(), |el| {
                        el.child(
                            div()
                                .id("project-filter-strip")
                                .flex()
                                .flex_row()
                                .overflow_x_scroll()
                                .gap_1()
                                .pb(px(2.))
                                .child(Self::render_filter_pill(
                                    "proj-pill-all",
                                    "All Projects",
                                    None,
                                    active_project.is_none(),
                                    cx.listener(|this, _, _, cx| {
                                        this.set_project_filter(None, cx);
                                    }),
                                ))
                                .children(top_projects.into_iter().enumerate().map(|(i, facet)| {
                                    let proj = facet.project.clone();
                                    let is_sel = active_project.as_deref() == Some(proj.as_str());
                                    let pill_id = format!("proj-pill-{i}");
                                    let click_proj = proj.clone();
                                    Self::render_filter_pill(
                                        pill_id,
                                        proj,
                                        Some(facet.session_count),
                                        is_sel,
                                        cx.listener(move |this, _, _, cx| {
                                            this.set_project_filter(
                                                Some(click_proj.clone()),
                                                cx,
                                            );
                                        }),
                                    )
                                })),
                        )
                    }),
            )
            // Body: Unindexed state OR virtualized catalogue + optional FTS5 matches section
            .child(if !has_store {
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .items_center()
                    .justify_center()
                    .gap_2p5()
                    .p_5()
                    .child(
                        div()
                            .text_size(px(13.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(FG_PRIMARY))
                            .child("No Obelisk SQLite index found"),
                    )
                    .child(
                        div()
                            .text_size(px(11.5))
                            .text_color(rgb(FG_MUTED))
                            .child(format!("Expected at {}", self.db_path.display())),
                    )
                    .child(
                        div()
                            .id("empty-run-build-btn")
                            .px_3()
                            .py_1p5()
                            .rounded_md()
                            .cursor_pointer()
                            .bg(rgb(ACCENT_SOFT_BG))
                            .border_1()
                            .border_color(rgb(ACCENT))
                            .hover(|s| s.bg(rgb(BG_HOVER)))
                            .text_size(px(12.))
                            .font_weight(FontWeight::MEDIUM)
                            .text_color(rgb(FG_PRIMARY))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.run_obelisk_build_async(cx);
                            }))
                            .child(if build_running {
                                "Indexing in background…"
                            } else {
                                "Run obelisk --build"
                            }),
                    )
                    .into_any_element()
            } else {
                div()
                    .flex()
                    .flex_col()
                    .flex_1()
                    .overflow_hidden()
                    // Virtualized Sessions Catalogue
                    .child(
                        div()
                            .flex_1()
                            .overflow_hidden()
                            .child(if total_rows == 0 {
                                div()
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .size_full()
                                    .p_4()
                                    .text_size(px(12.))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child("No sessions match active filters.")
                                    .into_any_element()
                            } else {
                                uniform_list(
                                    "sessions-catalogue",
                                    total_rows,
                                    cx.processor(|this, range: std::ops::Range<usize>, _window, cx| {
                                        let mut rows = Vec::with_capacity(range.len());
                                        for ix in range {
                                            let page_idx = ix / CATALOGUE_PAGE_SIZE;
                                            this.ensure_catalogue_page(page_idx);
                                            let summary = this.catalogue_cache.get_row(ix).cloned();
                                            let is_selected = summary.as_ref().is_some_and(|s| {
                                                this.selected_session_id.as_deref()
                                                    == Some(s.id.as_str())
                                            });
                                            rows.push(Self::render_catalogue_row(
                                                ix,
                                                summary,
                                                is_selected,
                                                cx,
                                            ));
                                        }
                                        rows
                                    }),
                                )
                                .size_full()
                                .into_any_element()
                            }),
                    )
                    // Collapsible / split FTS5 Message Matches section when search query is non-empty
                    .when(has_query, |el| {
                        el.child(
                            div()
                                .flex()
                                .flex_col()
                                .flex_shrink_0()
                                .when(!fts_collapsed, |d| d.h(px(240.)))
                                .border_t_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .bg(rgb(BG_APP))
                                .child(
                                    div()
                                        .id("fts-matches-header")
                                        .flex()
                                        .flex_row()
                                        .items_center()
                                        .justify_between()
                                        .px_3()
                                        .py_1p5()
                                        .cursor_pointer()
                                        .bg(rgb(BG_CARD))
                                        .hover(|s| s.bg(rgb(BG_HOVER)))
                                        .border_b_1()
                                        .border_color(rgb(BORDER_HAIRLINE))
                                        .on_click(cx.listener(|this, _, _, cx| {
                                            this.fts_panel_collapsed = !this.fts_panel_collapsed;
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
                                                        .child(if fts_collapsed { "▸" } else { "▾" }),
                                                )
                                                .child(
                                                    div()
                                                        .text_size(px(11.5))
                                                        .font_weight(FontWeight::SEMIBOLD)
                                                        .text_color(rgb(FG_PRIMARY))
                                                        .child("Message Matches (FTS5)"),
                                                ),
                                        )
                                        .child(
                                            div()
                                                .px_1p5()
                                                .rounded_sm()
                                                .bg(rgb(ACCENT_SOFT_BG))
                                                .text_size(px(10.5))
                                                .text_color(rgb(ACCENT))
                                                .child(fts_count.to_string()),
                                        ),
                                )
                                .when(!fts_collapsed, |panel| {
                                    panel.child(
                                        div().flex_1().overflow_hidden().child(if fts_count == 0 {
                                            div()
                                                .flex()
                                                .items_center()
                                                .justify_center()
                                                .size_full()
                                                .p_3()
                                                .text_size(px(11.5))
                                                .text_color(rgb(FG_SUBTLE))
                                                .child("No transcript message matches.")
                                                .into_any_element()
                                        } else {
                                            uniform_list(
                                                "fts-message-hits",
                                                fts_count,
                                                cx.processor(|this, range: std::ops::Range<usize>, _window, cx| {
                                                    let mut items = Vec::with_capacity(range.len());
                                                    for ix in range {
                                                        if let Some(hit) =
                                                            this.fts_hits.get(ix).cloned()
                                                        {
                                                            items.push(Self::render_fts_hit_row(
                                                                ix, hit, cx,
                                                            ));
                                                        }
                                                    }
                                                    items
                                                }),
                                            )
                                            .size_full()
                                            .into_any_element()
                                        }),
                                    )
                                }),
                        )
                    })
                    .into_any_element()
            })
    }

    fn render_filter_pill(
        id: impl Into<SharedString>,
        label: impl Into<SharedString>,
        count: Option<usize>,
        selected: bool,
        on_click: impl Fn(&gpui::ClickEvent, &mut gpui::Window, &mut gpui::App) + 'static,
    ) -> impl IntoElement {
        let id_str: SharedString = id.into();
        let label_str: SharedString = label.into();
        div()
            .id(ElementId::Name(id_str))
            .flex()
            .flex_row()
            .flex_shrink_0()
            .items_center()
            .gap_1()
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
            .on_click(on_click)
            .child(
                div()
                    .max_w(px(120.))
                    .truncate()
                    .text_size(px(10.5))
                    .text_color(if selected {
                        rgb(FG_PRIMARY)
                    } else {
                        rgb(FG_MUTED)
                    })
                    .child(label_str),
            )
            .when_some(count, |el, c| {
                el.child(
                    div()
                        .text_size(px(10.))
                        .text_color(if selected {
                            rgb(ACCENT)
                        } else {
                            rgb(FG_SUBTLE)
                        })
                        .child(c.to_string()),
                )
            })
    }

    fn render_catalogue_row(
        ix: usize,
        summary: Option<SessionSummary>,
        is_selected: bool,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let Some(session) = summary else {
            return div()
                .id(ElementId::NamedInteger("cat-placeholder".into(), ix as u64))
                .h(px(62.))
                .w_full()
                .px_3()
                .flex()
                .items_center()
                .border_b_1()
                .border_color(rgb(BORDER_HAIRLINE))
                .text_size(px(11.5))
                .text_color(rgb(FG_SUBTLE))
                .child("Loading…")
                .into_any_element();
        };

        let age_color = obelisk_age_color(session.effective_timestamp());
        let rel_age = format_relative_age(session.effective_timestamp());
        let title_text = session
            .title
            .as_deref()
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .unwrap_or("Untitled session")
            .to_string();
        let is_untitled = session
            .title
            .as_deref()
            .is_none_or(|t| t.trim().is_empty());
        let project = session
            .project
            .clone()
            .unwrap_or_else(|| "unscoped".to_string());
        let branch = session.git_branch.clone();
        let source = session.source.clone();
        let msg_count = session.message_count;
        let session_id = session.id.clone();

        div()
            .id(ElementId::NamedInteger("session-row".into(), ix as u64))
            .flex()
            .flex_row()
            .items_stretch()
            .w_full()
            .h(px(62.))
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
                this.select_session(&session_id, true);
                cx.notify();
            }))
            // Obelisk vertical age bar
            .child(div().w(px(3.5)).h_full().flex_shrink_0().bg(age_color))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .justify_center()
                    .gap_1()
                    .flex_1()
                    .overflow_hidden()
                    .px_2p5()
                    .py_1p5()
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
                                    .text_color(if is_untitled {
                                        rgb(FG_MUTED)
                                    } else {
                                        rgb(FG_PRIMARY)
                                    })
                                    .child(title_text),
                            )
                            .child(
                                div()
                                    .flex_shrink_0()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(rel_age),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .overflow_hidden()
                            .child(
                                div()
                                    .flex_shrink_0()
                                    .px_1p5()
                                    .rounded_xs()
                                    .bg(rgb(BG_CARD))
                                    .text_size(px(10.))
                                    .text_color(rgb(ACCENT))
                                    .child(source),
                            )
                            .child(
                                div()
                                    .max_w(px(130.))
                                    .truncate()
                                    .text_size(px(11.))
                                    .text_color(rgb(FG_MUTED))
                                    .child(project),
                            )
                            .when_some(branch.filter(|b| !b.is_empty()), |el, b| {
                                el.child(
                                    div()
                                        .max_w(px(85.))
                                        .truncate()
                                        .px_1()
                                        .rounded_xs()
                                        .bg(rgb(BG_APP))
                                        .text_size(px(10.))
                                        .text_color(rgb(FG_SUBTLE))
                                        .child(b),
                                )
                            })
                            .child(
                                div()
                                    .ml_auto()
                                    .flex_shrink_0()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_SUBTLE))
                                    .child(format!("{msg_count}m")),
                            ),
                    ),
            )
            .into_any_element()
    }

    fn render_fts_hit_row(ix: usize, hit: FtsMessageHit, cx: &mut Context<Self>) -> AnyElement {
        let session_id = hit.session_id.clone();
        let uuid = hit.uuid.clone();
        let role = hit.role.clone().unwrap_or_else(|| "msg".to_string());
        let project = hit
            .session_project
            .clone()
            .or(hit.session_title.clone())
            .unwrap_or_else(|| hit.source.clone());
        let ts = format_timestamp_short(hit.timestamp.as_deref());
        let segments = parse_fts_snippet_segments(&hit.snippet);

        div()
            .id(ElementId::NamedInteger("fts-hit-row".into(), ix as u64))
            .flex()
            .flex_col()
            .justify_center()
            .gap_0p5()
            .w_full()
            .h(px(56.))
            .px_3()
            .py_1()
            .cursor_pointer()
            .bg(rgb(BG_APP))
            .hover(|s| s.bg(rgb(BG_HOVER)))
            .border_b_1()
            .border_color(rgb(BORDER_HAIRLINE))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.open_session_and_reveal_message(&session_id, Some(&uuid), cx);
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
                            .flex()
                            .flex_row()
                            .items_center()
                            .gap_1p5()
                            .overflow_hidden()
                            .child(
                                div()
                                    .px_1()
                                    .rounded_xs()
                                    .bg(rgb(BG_CARD))
                                    .text_size(px(9.5))
                                    .text_color(rgb(ACCENT))
                                    .child(role),
                            )
                            .child(
                                div()
                                    .max_w(px(175.))
                                    .truncate()
                                    .text_size(px(10.5))
                                    .text_color(rgb(FG_MUTED))
                                    .child(project),
                            ),
                    )
                    .child(
                        div()
                            .flex_shrink_0()
                            .text_size(px(10.))
                            .text_color(rgb(FG_SUBTLE))
                            .child(ts),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .overflow_hidden()
                    .w_full()
                    .children(segments.into_iter().take(7).map(|(seg, highlighted)| {
                        div()
                            .flex_shrink_0()
                            .text_size(px(11.))
                            .when(highlighted, |d| {
                                d.px(px(2.))
                                    .rounded_xs()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                            })
                            .when(!highlighted, |d| d.text_color(rgb(FG_MUTED)))
                            .child(seg)
                    })),
            )
            .into_any_element()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_fts_snippet_guillemets_into_highlighted_segments() {
        let segs = parse_fts_snippet_segments("opened «writer.lock.sqlite» in «WAL» mode");
        assert_eq!(
            segs,
            vec![
                ("opened ".to_string(), false),
                ("writer.lock.sqlite".to_string(), true),
                (" in ".to_string(), false),
                ("WAL".to_string(), true),
                (" mode".to_string(), false),
            ]
        );
    }
}
