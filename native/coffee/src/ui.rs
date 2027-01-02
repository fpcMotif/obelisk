// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::fmt::Display;

use coffee::{Cursor, Node, Role, col, rgb, row, text};
use obelisk_store::{MemoryBodySource, SessionSummary};

use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_CARD, BG_HOVER, BG_SELECTED, BORDER_HAIRLINE, FG_MUTED, FG_PRIMARY,
    FG_SUBTLE,
};

pub fn label(value: impl Display, size: f32, color: u32) -> Node {
    text(value).size(size).color(rgb(color))
}

pub fn mono_label(value: impl Display, size: f32, color: u32) -> Node {
    text(value).mono().size(size).color(rgb(color))
}

pub fn badge(value: impl Display, bg: u32, fg: u32) -> Node {
    row()
        .shrink(0.0)
        .px(6)
        .py(2)
        .rounded(4)
        .items_center()
        .bg(rgb(bg))
        .child(label(value, 10.0, fg))
}

pub fn pill(key: &str, name: &str, selected: bool) -> Node {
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

pub fn filter_pill(key: &str, name: &str, count: Option<usize>, selected: bool) -> Node {
    let mut node = row()
        .key(key)
        .ax(Role::Button)
        .ax_selected(selected)
        .label(name)
        .shrink(0.0)
        .items_center()
        .gap(4)
        .px(8)
        .py(2)
        .rounded(4)
        .cursor(Cursor::Pointer)
        .bg(rgb(if selected { ACCENT_SOFT_BG } else { BG_CARD }))
        .border(1, rgb(if selected { ACCENT } else { BORDER_HAIRLINE }))
        .when(!selected, |n| n.hover(|s| s.bg(rgb(BG_HOVER))))
        .child(
            label(name, 10.5, if selected { FG_PRIMARY } else { FG_MUTED })
                .max_w(160)
                .truncate(),
        );
    if let Some(c) = count {
        node = node.child(label(c, 10.0, if selected { ACCENT } else { FG_SUBTLE }));
    }
    node
}

pub fn action_button(key: &str, text: &str, accent: bool) -> Node {
    row()
        .key(key)
        .ax(Role::Button)
        .label(text)
        .shrink(0.0)
        .h(26)
        .px(10)
        .rounded(5)
        .items_center()
        .cursor(Cursor::Pointer)
        .bg(rgb(if accent { ACCENT_SOFT_BG } else { BG_CARD }))
        .border(1, rgb(if accent { ACCENT } else { BORDER_HAIRLINE }))
        .hover(move |n| {
            n.bg(rgb(if accent { BG_SELECTED } else { BG_HOVER }))
                .border(1, rgb(if accent { ACCENT } else { FG_SUBTLE }))
        })
        .child(label(text, 11.0, FG_PRIMARY).medium())
}

pub fn pending(key: &str, message: &str) -> Node {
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

pub fn session_title(session: &SessionSummary) -> &str {
    session
        .title
        .as_deref()
        .map(str::trim)
        .filter(|title| !title.is_empty())
        .unwrap_or("Untitled session")
}

pub fn body_source_label(source: MemoryBodySource) -> &'static str {
    match source {
        MemoryBodySource::InlineColumn => "Inline SQL",
        MemoryBodySource::LocalFile => "Local Markdown",
        MemoryBodySource::SummaryFallback => "Summary Fallback",
    }
}
