// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use coffee::{Cx, Node, View, col, pt, rgb, row, spacer};

use crate::sessions_view::SESSION_H;
use crate::theme::{
    BG_APP, BG_PANEL, BORDER_HAIRLINE, DIFF_DEL_BG, DIFF_DEL_FG, FG_SUBTLE, WARNING_BG, WARNING_FG,
};
use crate::ui::{action_button, label, pill};
use crate::viewer::{Tab, Viewer};

impl View for Viewer {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let win = cx.window_size();
        let top = (cx.scroll_offset("sessions").y.max(0.0) / SESSION_H) as usize;
        let shown = (win.h / SESSION_H) as usize + 2;
        self.show_rows(top, top + shown);

        if self.tab == Tab::Sessions {
            if !self.active_items().is_empty() {
                self.last_timeline_scroll_y = cx.scroll_offset("timeline").y.max(0.0);
            } else {
                self.last_timeline_scroll_y = 0.0;
            }
            let pane_w = (win.w - 370.0).max(320.0);
            self.ensure_timeline_heights(pane_w);
            if !self.active_items().is_empty() {
                if let Some(ix) = self.pending_scroll_to_item.take() {
                    let y: f32 = (0..ix).map(|i| self.timeline_row_height(i)).sum();
                    self.pending_scroll_y = None;
                    self.last_timeline_scroll_y = y;
                    cx.scroll_to("timeline", pt(0.0, y), false);
                } else if let Some(y) = self.pending_scroll_y.take() {
                    let target = y.max(0.0);
                    self.last_timeline_scroll_y = target;
                    cx.scroll_to("timeline", pt(0.0, target), false);
                }
            } else {
                self.pending_scroll_to_item = None;
                self.pending_scroll_y = None;
            }
        }

        let body = match self.tab {
            Tab::Sessions => row()
                .grow()
                .min_h(0)
                .child(self.render_sessions_sidebar())
                .child(self.render_timeline_pane()),
            Tab::Memories => self.render_memories_tab(),
            Tab::Settings => self.render_settings_tab(),
        };

        let mut root = col()
            .size_full()
            .bg(rgb(BG_APP))
            .on_key("cmd-1", |v: &mut Viewer, _, _| v.tab = Tab::Sessions)
            .on_key("cmd-2", |v: &mut Viewer, _, _| v.tab = Tab::Memories)
            .on_key("cmd-3", |v: &mut Viewer, _, _| v.tab = Tab::Settings)
            .on_key("cmd-r", |v: &mut Viewer, _, _| {
                v.refresh();
                v.status_notice = Some("Refreshed read-only SQLite WAL snapshot".into());
            })
            .on_key("cmd-f", |v: &mut Viewer, _, cx| {
                v.tab = Tab::Sessions;
                cx.focus("sessions-search");
            })
            .on_key("escape", |v: &mut Viewer, _, cx| {
                v.back(cx);
            })
            .child(self.chrome());

        if let Some(warning) = self.legacy_warning.as_deref() {
            root = root.child(self.legacy_warning_banner(warning));
        }
        if let Some(message) = self.error.as_deref() {
            root = root.child(self.error_banner(message));
        }
        root.child(body)
    }
}

impl Viewer {
    fn chrome(&self) -> Node {
        row()
            .h(44)
            .shrink(0.0)
            .pl(88)
            .pr(14)
            .gap(6)
            .items_center()
            .bg(rgb(BG_PANEL))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .titlebar_drag()
            .children(Tab::ALL.map(|(tab, key, name)| {
                pill(key, name, self.tab == tab).on_click(move |v: &mut Viewer, _, _| v.tab = tab)
            }))
            .child(spacer())
            .child(
                label(
                    format!("{} sessions", self.stats.total_sessions),
                    11.0,
                    FG_SUBTLE,
                )
                .key("session-total"),
            )
    }

    fn legacy_warning_banner(&self, message: &str) -> Node {
        row()
            .key("legacy-warning")
            .shrink(0.0)
            .w_full()
            .px(14)
            .py(6)
            .bg(rgb(WARNING_BG))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .child(label(message, 11.5, WARNING_FG).grow().min_w(0))
    }

    fn error_banner(&self, message: &str) -> Node {
        row()
            .key("error")
            .shrink(0.0)
            .w_full()
            .px(14)
            .py(6)
            .gap(10)
            .items_center()
            .justify_between()
            .bg(rgb(DIFF_DEL_BG))
            .border_b(1, rgb(BORDER_HAIRLINE))
            .child(label(message, 11.5, DIFF_DEL_FG).grow().min_w(0))
            .child(
                action_button("dismiss-error-banner", "Dismiss", false)
                    .on_click(|v: &mut Viewer, _, _| v.error = None),
            )
    }
}
