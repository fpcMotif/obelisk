use coffee::*;
use obelisk_store::{SessionSummary, TimelineItem, TimelineItemKind};

use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_HOVER, BG_PANEL, BG_SELECTED, BORDER_HAIRLINE,
    FG_MUTED, FG_PRIMARY, FG_SUBTLE, WARNING_BG, WARNING_FG, format_relative_age,
    format_timestamp_short, obelisk_age_color,
};
use crate::viewer::{Tab, Viewer};

const SESSION_H: f32 = 52.0;
const ITEM_H: f32 = 64.0;

impl View for Viewer {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let top = (cx.scroll_offset("sessions").y.max(0.0) / SESSION_H) as usize;
        let shown = (cx.window_size().h / SESSION_H) as usize + 2;
        self.show_rows(top, top + shown);
        let body = match self.tab {
            Tab::Sessions => row()
                .grow()
                .min_h(0)
                .child(self.sidebar())
                .child(self.timeline()),
            Tab::Memories => pending("memories", "Memories are not ported yet"),
            Tab::Settings => pending("settings", "Settings are not ported yet"),
        };
        col()
            .size_full()
            .bg(rgb(BG_APP))
            .on_key("cmd-1", |v: &mut Viewer, _, _| v.tab = Tab::Sessions)
            .on_key("cmd-2", |v: &mut Viewer, _, _| v.tab = Tab::Memories)
            .on_key("cmd-3", |v: &mut Viewer, _, _| v.tab = Tab::Settings)
            .on_key("cmd-r", |v: &mut Viewer, _, _| v.refresh())
            .on_key("cmd-f", |v: &mut Viewer, _, cx| {
                v.tab = Tab::Sessions;
                cx.focus("sessions-search");
            })
            .on_key("escape", |v: &mut Viewer, _, cx| {
                v.back();
                cx.blur();
            })
            .child(self.chrome())
            .when(self.error.is_some(), |n| n.child(self.error_banner()))
            .child(body)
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

    fn error_banner(&self) -> Node {
        let message = self.error.as_deref().unwrap_or_default();
        row()
            .key("error")
            .shrink(0.0)
            .px(14)
            .py(6)
            .bg(rgb(WARNING_BG))
            .child(label(message, 11.0, WARNING_FG))
    }

    fn sidebar(&self) -> Node {
        let side = col()
            .w(370)
            .h_full()
            .shrink(0.0)
            .bg(rgb(BG_PANEL))
            .border_r(1, rgb(BORDER_HAIRLINE))
            .child(self.filters());
        if !self.has_store() {
            return side.child(pending(
                "no-database",
                "No index yet. Run `obelisk --build` to create it.",
            ));
        }
        if self.total == 0 {
            return side.child(pending("no-sessions", "No sessions match."));
        }
        side.child(
            list(self.total)
                .key("sessions")
                .grow()
                .indicators()
                .item_height(SESSION_H)
                .item(|v: &Viewer, i| match v.session(i) {
                    Some(session) => v.session_row(session),
                    None => row().h(SESSION_H),
                }),
        )
    }

    fn filters(&self) -> Node {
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
                    .placeholder("Search sessions (⌘F)")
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
    }

    fn session_row(&self, session: &SessionSummary) -> Node {
        let id = session.id.clone();
        let when = session.effective_timestamp();
        let selected = self.selected.as_deref() == Some(id.as_str());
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
            .label(title(session))
            .h(SESSION_H)
            .w_full()
            .pr(10)
            .gap(9)
            .items_center()
            .cursor(Cursor::Pointer)
            .border_b(1, rgb(BORDER_HAIRLINE))
            .when(selected, |n| n.bg(rgb(BG_SELECTED)))
            .hover(|n| n.bg(rgb(BG_HOVER)))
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
                    .child(label(title(session), 12.0, FG_PRIMARY).truncate())
                    .child(label(about, 10.5, FG_MUTED).truncate()),
            )
            .child(label(format_relative_age(when), 10.5, FG_SUBTLE).shrink(0.0))
    }

    fn timeline(&self) -> Node {
        let Some((detail, session)) = self
            .detail
            .as_ref()
            .and_then(|detail| Some((detail, detail.session.as_ref()?)))
        else {
            return pending("no-selection", "Choose a session to read it.");
        };
        let about = format!(
            "{} · {} · {}",
            session.source,
            session.git_branch.as_deref().unwrap_or("no branch"),
            format_timestamp_short(session.started_at.as_deref())
        );
        col()
            .key("session-detail")
            .grow()
            .min_w(0)
            .h_full()
            .child(
                col()
                    .shrink(0.0)
                    .p(14)
                    .gap(4)
                    .border_b(1, rgb(BORDER_HAIRLINE))
                    .child(
                        label(title(session), 15.0, FG_PRIMARY)
                            .bold()
                            .truncate()
                            .key("detail-title"),
                    )
                    .child(label(about, 11.0, FG_MUTED).key("detail-about")),
            )
            .child(
                list(detail.items.len())
                    .key("timeline")
                    .grow()
                    .indicators()
                    .item_height(ITEM_H)
                    .item(|v: &Viewer, i| {
                        let item = v.detail.as_ref().and_then(|d| d.items.get(i));
                        item.map_or_else(|| row().h(ITEM_H), timeline_row)
                    }),
            )
    }
}

fn timeline_row(item: &TimelineItem) -> Node {
    let kind = match item.kind {
        TimelineItemKind::Message => item.message.msg_type.as_deref().unwrap_or("message"),
        TimelineItemKind::Thinking => "thinking",
        TimelineItemKind::Meta => "meta",
        TimelineItemKind::Skill => "skill",
        TimelineItemKind::Workflow { .. } => "workflow",
        TimelineItemKind::WorkflowTools { .. } => "workflow tools",
    };
    let body = item
        .message
        .text
        .as_deref()
        .or(item.message.thinking.as_deref())
        .unwrap_or_default();
    let preview: String = body.chars().take(400).collect();
    col()
        .key(format!("item-{}", item.key))
        .h(ITEM_H)
        .w_full()
        .px(14)
        .py(8)
        .gap(3)
        .clip()
        .border_b(1, rgb(BORDER_HAIRLINE))
        .child(label(kind, 10.5, ACCENT))
        .child(label(preview.replace('\n', " "), 12.0, FG_PRIMARY).lines(2))
}

fn title(session: &SessionSummary) -> &str {
    session
        .title
        .as_deref()
        .filter(|title| !title.is_empty())
        .unwrap_or("Untitled session")
}

fn label(value: impl std::fmt::Display, size: f32, color: u32) -> Node {
    text(value).size(size).color(rgb(color))
}

fn pending(key: &str, message: &str) -> Node {
    col()
        .key(key)
        .label(message)
        .grow()
        .h_full()
        .p(20)
        .items_center()
        .justify_center()
        .child(label(message, 12.0, FG_SUBTLE))
}

fn pill(key: &str, name: &str, selected: bool) -> Node {
    row()
        .key(key)
        .ax(Role::Button)
        .ax_selected(selected)
        .label(name)
        .h(24)
        .px(10)
        .rounded(5)
        .items_center()
        .cursor(Cursor::Pointer)
        .bg(rgb(if selected { ACCENT_SOFT_BG } else { BG_CARD }))
        .border(1, rgb(if selected { ACCENT } else { BORDER_HAIRLINE }))
        .hover(move |n| n.border(1, rgb(if selected { ACCENT } else { FG_SUBTLE })))
        .child(label(
            name,
            11.0,
            if selected { FG_PRIMARY } else { FG_MUTED },
        ))
}
