// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use coffee::{Cursor, Node, Role, col, input, list, pt, rgb, rich, row, spacer, span};
use obelisk_store::{FtsMessageHit, SessionSummary, SourceFilter};

use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_HOVER, BG_PANEL, BG_SELECTED, BORDER_HAIRLINE,
    FG_MUTED, FG_PRIMARY, FG_SUBTLE, format_relative_age, format_timestamp_short,
    obelisk_age_color,
};
use crate::ui::{action_button, badge, filter_pill, label, pending, pill, session_title};
use crate::viewer::{Viewer, parse_fts_snippet_segments};

pub const SESSION_H: f32 = 52.0;
pub const FTS_HIT_H: f32 = 56.0;

impl Viewer {
    pub fn render_sessions_sidebar(&self) -> Node {
        col()
            .w(370)
            .h_full()
            .shrink(0.0)
            .bg(rgb(BG_PANEL))
            .border_r(1, rgb(BORDER_HAIRLINE))
            .child(self.render_sessions_filters())
            .child(if !self.has_store() {
                col()
                    .key("no-database")
                    .grow()
                    .h_full()
                    .p(20)
                    .gap(12)
                    .items_center()
                    .justify_center()
                    .child(
                        label(
                            "No index yet. Run `obelisk --build` to create it.",
                            12.0,
                            FG_SUBTLE,
                        )
                        .text_center(),
                    )
                    .child(
                        action_button(
                            "empty-run-build-btn",
                            if self.build_in_progress {
                                "Indexing in background…"
                            } else {
                                "Run obelisk --build"
                            },
                            true,
                        )
                        .on_click(|v: &mut Viewer, _, cx| v.run_obelisk_build_async(cx)),
                    )
            } else {
                col()
                    .grow()
                    .min_h(0)
                    .clip()
                    .child(if self.total == 0 {
                        col()
                            .grow()
                            .min_h(0)
                            .clip()
                            .child(pending("no-sessions", "No sessions match."))
                    } else {
                        list(self.total)
                            .key("sessions")
                            .grow()
                            .min_h(0)
                            .indicators()
                            .item_height(SESSION_H)
                            .item(|v: &Viewer, i| match v.session(i) {
                                Some(s) => v.session_row(s),
                                None => row().h(SESSION_H),
                            })
                    })
                    .when(!self.query.trim().is_empty(), |n| {
                        n.child(self.render_fts_matches_panel())
                    })
            })
    }

    fn render_sessions_filters(&self) -> Node {
        let normal = format!("Normal ({})", self.stats.titled_sessions);
        let quiet = format!("Quiet ({})", self.stats.quiet_sessions);
        col()
            .shrink(0.0)
            .p(10)
            .gap(8)
            .border_b(1, rgb(BORDER_HAIRLINE))
            .child(
                input(&self.query)
                    .key("sessions-search")
                    .label("Search sessions")
                    .placeholder("Search sessions & messages_fts… (⌘F)")
                    .h(28)
                    .px(8)
                    .py(6)
                    .rounded(6)
                    .size(12)
                    .color(rgb(FG_PRIMARY))
                    .bg(rgb(BG_CARD))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .on_change(|v: &mut Viewer, e, _| v.find(e.text)),
            )
            .child(
                row()
                    .gap(4)
                    .items_center()
                    .child(
                        pill("normal-sessions", &normal, !self.quiet)
                            .on_click(|v: &mut Viewer, _, _| v.set_quiet(false)),
                    )
                    .child(
                        pill("quiet-sessions", &quiet, self.quiet)
                            .on_click(|v: &mut Viewer, _, _| v.set_quiet(true)),
                    )
                    .child(spacer())
                    .child(
                        label(format!("{} shown", self.total), 11.0, FG_SUBTLE).key("shown-count"),
                    ),
            )
            .child(
                row()
                    .key("source-filter-strip")
                    .wrap()
                    .gap(4)
                    .child(
                        filter_pill(
                            "src-pill-all",
                            "all",
                            None,
                            self.source_filter == SourceFilter::All,
                        )
                        .on_click(|v: &mut Viewer, _, _| v.set_source_filter(SourceFilter::All)),
                    )
                    .children(self.sources.iter().map(|stat| {
                        let src = stat.source.clone();
                        let selected = match &self.source_filter {
                            SourceFilter::Specific(s) => s == &src,
                            SourceFilter::DefaultClaude => src == "claude",
                            SourceFilter::All => false,
                        };
                        let key = format!("src-pill-{src}");
                        let click_src = src.clone();
                        filter_pill(&key, &src, Some(stat.session_count), selected).on_click(
                            move |v: &mut Viewer, _, _| {
                                v.set_source_filter(SourceFilter::Specific(click_src.clone()));
                            },
                        )
                    })),
            )
            .when(!self.projects.is_empty(), |n| {
                n.child(
                    row()
                        .key("project-filter-strip")
                        .w_full()
                        .min_w(0)
                        .scroll_x()
                        .gap(4)
                        .pb(2)
                        .child(
                            filter_pill(
                                "proj-pill-all",
                                "All Projects",
                                None,
                                self.project_filter.is_none(),
                            )
                            .on_click(|v: &mut Viewer, _, _| v.set_project_filter(None)),
                        )
                        .children(self.projects.iter().take(12).enumerate().map(|(i, facet)| {
                            let proj = facet.project.clone();
                            let selected = self.project_filter.as_deref() == Some(proj.as_str());
                            let key = format!("proj-pill-{i}");
                            let click_proj = proj.clone();
                            filter_pill(&key, &proj, Some(facet.session_count), selected).on_click(
                                move |v: &mut Viewer, _, _| {
                                    v.set_project_filter(Some(click_proj.clone()));
                                },
                            )
                        })),
                )
            })
    }

    fn session_row(&self, session: &SessionSummary) -> Node {
        let id = session.id.clone();
        let when = session.effective_timestamp();
        let selected = self.selected.as_deref() == Some(id.as_str());
        let title_str = session_title(session);
        let is_untitled = session.title.as_deref().is_none_or(|t| t.trim().is_empty());
        let about = format!(
            "{} · {} · {} messages",
            session.source,
            session.project.as_deref().unwrap_or("no project"),
            session.message_count
        );
        row()
            .key(format!("session-{id}"))
            .ax(Role::Row)
            .ax_selected(selected)
            .label(title_str)
            .h(SESSION_H)
            .w_full()
            .pr(10)
            .gap(9)
            .items_center()
            .cursor(Cursor::Pointer)
            .border_b(1, rgb(BORDER_HAIRLINE))
            .when(selected, |n| n.bg(rgb(BG_SELECTED)))
            .when(!selected, |n| n.hover(|s| s.bg(rgb(BG_HOVER))))
            .on_click(move |v: &mut Viewer, _, cx| {
                v.select(&id);
                cx.scroll_to("timeline", pt(0.0, 0.0), false);
            })
            .child(col().w(3).h_full().shrink(0.0).bg(obelisk_age_color(when)))
            .child(
                col()
                    .grow()
                    .min_w(0)
                    .gap(3)
                    .child(
                        label(
                            title_str,
                            12.0,
                            if is_untitled { FG_MUTED } else { FG_PRIMARY },
                        )
                        .when(selected, |n| n.weight(600))
                        .when(!selected, |n| n.medium())
                        .truncate(),
                    )
                    .child(label(about, 10.5, FG_MUTED).truncate()),
            )
            .child(label(format_relative_age(when), 10.5, FG_SUBTLE).shrink(0.0))
    }

    fn render_fts_matches_panel(&self) -> Node {
        let collapsed = self.fts_panel_collapsed;
        let count = self.fts_hits.len();
        col()
            .shrink(0.0)
            .w_full()
            .border_t(1, rgb(BORDER_HAIRLINE))
            .bg(rgb(BG_APP))
            .child(
                row()
                    .key("fts-matches-header")
                    .ax(Role::Button)
                    .label("Message Matches (FTS5)")
                    .shrink(0.0)
                    .w_full()
                    .px(12)
                    .py(6)
                    .items_center()
                    .justify_between()
                    .cursor(Cursor::Pointer)
                    .bg(rgb(BG_CARD))
                    .hover(|n| n.bg(rgb(BG_HOVER)))
                    .border_b(1, rgb(BORDER_HAIRLINE))
                    .on_click(|v: &mut Viewer, _, _| {
                        v.fts_panel_collapsed = !v.fts_panel_collapsed;
                    })
                    .child(
                        row()
                            .items_center()
                            .gap(6)
                            .child(label(if collapsed { "▸" } else { "▾" }, 10.5, ACCENT))
                            .child(label("Message Matches (FTS5)", 11.5, FG_PRIMARY).weight(600)),
                    )
                    .child(badge(count, ACCENT_SOFT_BG, ACCENT).key("fts-matches-count")),
            )
            .when(!collapsed, |n| {
                n.child(
                    col()
                        .key("fts-matches-body")
                        .h(240)
                        .shrink(0.0)
                        .w_full()
                        .clip()
                        .bg(rgb(BG_APP))
                        .child(if count == 0 {
                            pending("fts-empty", "No transcript message matches.")
                        } else {
                            list(count)
                                .key("fts-matches-list")
                                .grow()
                                .min_h(0)
                                .indicators()
                                .item_height(FTS_HIT_H)
                                .item(|v: &Viewer, i| match v.fts_hits.get(i) {
                                    Some(hit) => v.fts_hit_row(i, hit),
                                    None => row().h(FTS_HIT_H),
                                })
                        }),
                )
            })
    }

    fn fts_hit_row(&self, i: usize, hit: &FtsMessageHit) -> Node {
        let sid = hit.session_id.clone();
        let uuid = hit.uuid.clone();
        let role = hit.role.as_deref().unwrap_or("msg");
        let context = hit
            .session_project
            .as_deref()
            .or(hit.session_title.as_deref())
            .unwrap_or(&hit.source);
        let ts = format_timestamp_short(hit.timestamp.as_deref());
        let spans = parse_fts_snippet_segments(&hit.snippet)
            .into_iter()
            .take(7)
            .map(|(seg, highlighted)| {
                if highlighted {
                    span(seg)
                        .size(10.5)
                        .bold()
                        .color(rgb(FG_PRIMARY))
                        .bg(rgb(ACCENT_SOFT_BG))
                        .rounded(2)
                } else {
                    span(seg).size(10.5).color(rgb(FG_MUTED))
                }
            });

        col()
            .key(format!("fts-hit-{i}"))
            .ax(Role::Button)
            .label(context)
            .w_full()
            .h(FTS_HIT_H)
            .px(12)
            .py(4)
            .gap(2)
            .justify_center()
            .clip()
            .cursor(Cursor::Pointer)
            .bg(rgb(BG_APP))
            .hover(|n| n.bg(rgb(BG_HOVER)))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .on_click(move |v: &mut Viewer, _, _| {
                v.open_session_and_reveal_message(&sid, Some(&uuid));
            })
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
                            .gap(6)
                            .child(badge(role, BG_CARD, ACCENT))
                            .child(label(context, 10.5, FG_MUTED).grow().min_w(0).truncate()),
                    )
                    .child(label(ts, 10.0, FG_SUBTLE).shrink(0.0)),
            )
            .child(
                rich(spans)
                    .w_full()
                    .size(10.5)
                    .color(rgb(FG_MUTED))
                    .truncate(),
            )
    }
}
