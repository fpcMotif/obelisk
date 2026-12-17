// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::borrow::Cow;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};

use obelisk_store::{MemoryRecord, MemoryScope, ResolvedMemoryBody, format_project_label};
use rune::{Cursor, El, GrowthSpec, Key, KeyEvent, ScrollSpec, Tx, col, memo, row, spacer, text};
use rune_kit::{
    Badge, BadgeVariant, Button, ButtonVariant, CodeView, ControlSize, IconButton,
    IconButtonVariant, Kit, Markdown, ScrollBar, SegmentedControl, TextInput,
};
use rune_theme_opencode::icons;

use crate::app::ObeliskApp;
use crate::theme::{format_short_timestamp, obelisk_tokens};

pub fn render_memories_workspace(s: &ObeliskApp, k: &Kit) -> El {
    let left = render_memories_sidebar(s, k);
    let right = render_memory_detail_pane(s, k);

    row()
        .key("memories-split")
        .w_full()
        .h_full()
        .min_h(0.0)
        .child(
            col()
                .w(388.0)
                .h_full()
                .min_h(0.0)
                .border_sides([0.0, 1.0, 0.0, 0.0], k.c.border_weak)
                .child(left),
        )
        .child(
            col()
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .h_full()
                .min_h(0.0)
                .child(right),
        )
}

fn scope_to_index(scope: MemoryScope) -> usize {
    match scope {
        MemoryScope::Active => 0,
        MemoryScope::Archived => 1,
        MemoryScope::All => 2,
    }
}

fn index_to_scope(idx: usize) -> MemoryScope {
    match idx {
        0 => MemoryScope::Active,
        1 => MemoryScope::Archived,
        _ => MemoryScope::All,
    }
}

fn render_memories_sidebar(s: &ObeliskApp, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);

    let scope_tabs = SegmentedControl::new(
        &["Active", "Archived", "All"],
        Some(scope_to_index(s.memory_scope)),
    )
    .key("memories-scope")
    .width(None)
    .on_pick(|s: &mut ObeliskApp, idx, tx| {
        s.set_memory_scope(index_to_scope(idx), tx);
    })
    .build(k);

    let search_box = TextInput::new(&s.memory_search_edit)
        .width(None)
        .label("Search memories")
        .placeholder("Search summary, path, or markdown body…")
        .leading_icon(&icons::MAGNIFYING_GLASS)
        .clear_button()
        .clear_button_label("Clear memory search")
        .on_key_preview(|s: &mut ObeliskApp, ev: &KeyEvent, tx| {
            if ev.key == Key::Escape && !s.memory_search_edit.text.is_empty() {
                s.clear_memory_search(tx);
                return true;
            }
            false
        })
        .on_edit(|s: &mut ObeliskApp| &mut s.memory_search_edit)
        .on_change(|s: &mut ObeliskApp, tx| {
            s.on_memory_search_changed(tx);
        })
        .on_action(|s: &mut ObeliskApp, tx| {
            s.clear_memory_search(tx);
        })
        .build(k)
        .key("memories-search");

    let schema_badge_label = if s.memory_caps.has_body_col && s.memory_caps.has_updated_at_col {
        "Sync-ready schema (body + updated_at)"
    } else if s.memory_caps.has_memories_table {
        "Stock schema (local path fallback)"
    } else {
        "No memories table"
    };

    let header = col()
        .w_full()
        .px(12.0)
        .py(10.0)
        .gap(8.0)
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
        .child(scope_tabs)
        .child(search_box)
        .child(
            row()
                .w_full()
                .flex_wrap()
                .gap(6.0)
                .center_y()
                .justify_between()
                .child(
                    Badge::new(schema_badge_label)
                        .variant(BadgeVariant::Subtle)
                        .mono()
                        .non_live()
                        .build(k),
                )
                .child(
                    text(format!("{} items", s.memories.len()))
                        .font(k.ty.mono)
                        .color(k.c.text_faint),
                ),
        );

    let list_body = if s.memories.is_empty() {
        col()
            .key("memories-empty")
            .w_full()
            .grow(1.0)
            .padding(20.0)
            .gap(6.0)
            .justify_center()
            .child(
                text("No memories in this scope")
                    .font(k.ty.body_medium)
                    .color(k.c.text_strong),
            )
            .child(
                text("Switch scope between Active, Archived, and All or clear the search filter.")
                    .font(k.ty.text_small)
                    .color(k.c.text_muted)
                    .w_full()
                    .wrap_anywhere(),
            )
    } else {
        let kit = k.clone();
        col()
            .key("memories-scroll")
            .w_full()
            .grow(1.0)
            .min_h(0.0)
            .scroll(ScrollSpec {
                stick_bottom: false,
            })
            .child(
                col()
                    .key("memories-rows")
                    .w_full()
                    .px(8.0)
                    .py(6.0)
                    .gap(4.0)
                    .growth(GrowthSpec::default())
                    .virtual_rows_version((s.memories_revision, k.dark))
                    .virtual_selected_row(s.selected_memory_row_key.as_deref())
                    .virtual_rows(
                        s.memories.len(),
                        76.0,
                        |s: &ObeliskApp, i| Cow::Borrowed(s.memory_row_keys[i].as_str()),
                        move |s: &ObeliskApp, i| {
                            let mem = &s.memories[i];
                            let selected = s.selected_memory_id.as_deref() == Some(mem.id.as_str());
                            let id = mem.id.clone();
                            let h = hash_memory_record(mem);
                            memo(&mem.id, (h, selected, kit.dark), || {
                                render_memory_list_row(mem, selected, &kit).on_press(
                                    move |s: &mut ObeliskApp, tx: &mut Tx| {
                                        s.select_memory(&id, tx);
                                    },
                                )
                            })
                        },
                    ),
            )
            .scroll_bar(k)
    };

    col()
        .key("memories-pane")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(tok.sidebar_bg)
        .child(header)
        .child(list_body)
}

fn render_memory_list_row(mem: &MemoryRecord, selected: bool, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let bg = if selected {
        tok.accent_soft
    } else {
        k.c.bg_base.alpha(0.0)
    };
    let border_col = if selected {
        tok.accent.alpha(0.55)
    } else {
        k.c.border_weak
    };

    let sync_badge = if mem.has_inline_body() {
        Badge::new("Inline body")
            .variant(BadgeVariant::Accent)
            .mono()
            .non_live()
            .build(k)
    } else {
        Badge::new("Local file")
            .variant(BadgeVariant::Neutral)
            .mono()
            .non_live()
            .build(k)
    };

    let mut badges_row = row()
        .w_full()
        .flex_wrap()
        .gap(6.0)
        .center_y()
        .child(sync_badge)
        .child(
            text(format_project_label(mem.project.as_deref(), None))
                .font(k.ty.mono)
                .color(k.c.text_muted)
                .shrink()
                .min_w(0.0)
                .truncate(),
        );

    if mem.is_deleted() {
        badges_row = badges_row.child(
            Badge::new("Tombstone")
                .variant(BadgeVariant::Danger)
                .mono()
                .non_live()
                .build(k),
        );
    }

    badges_row = badges_row.child(spacer()).child(
        text(format_short_timestamp(mem.effective_updated_at()))
            .font(k.ty.mono)
            .color(k.c.text_faint),
    );

    col()
        .w_full()
        .min_h(72.0)
        .px(10.0)
        .py(8.0)
        .gap(6.0)
        .radius(k.radius.md)
        .fill(bg)
        .hover_fill(if selected { tok.accent_soft } else { k.c.hover })
        .border(1.0, border_col)
        .cursor(Cursor::Pointer)
        .child(
            text(mem.display_title().to_owned())
                .font(k.ty.ui_medium)
                .color(if selected {
                    k.c.text_strong
                } else {
                    k.c.text_base
                })
                .w_full()
                .truncate(),
        )
        .child(badges_row)
}

fn render_memory_detail_pane(s: &ObeliskApp, k: &Kit) -> El {
    let Some(mem) = s.selected_memory() else {
        return col()
            .key("memory-detail-empty")
            .w_full()
            .h_full()
            .padding(32.0)
            .center()
            .fill(k.c.bg_base)
            .child(
                text("Select a durable memory record to inspect its provenance and markdown body.")
                    .font(k.ty.text_small)
                    .color(k.c.text_muted),
            );
    };

    let markdown_str = s.selected_memory_body.markdown_or_placeholder();
    let copy_text = markdown_str.to_owned();

    // Header bar with title, Rendered/Raw toggle, Copy, and Open Source Session
    let mut actions = row().flex_wrap().gap(8.0).center_y();

    if let Some(session_id) = mem.session_id.as_deref().filter(|id| !id.is_empty()) {
        let sid = session_id.to_owned();
        let msg_start = mem.message_start.clone();
        actions = actions.child(
            Button::new("Open Source Session")
                .control_size(ControlSize::Regular)
                .variant(ButtonVariant::Contrast)
                .icon(&icons::ARROW_UP_RIGHT)
                .on_press(move |s: &mut ObeliskApp, tx: &mut Tx| {
                    s.jump_from_memory_to_session(&sid, msg_start.as_deref(), tx);
                })
                .build(k)
                .key("btn-memory-open-session"),
        );
    }

    actions = actions
        .child(
            Button::new(if s.memory_show_raw {
                "Rendered"
            } else {
                "Raw Source"
            })
            .control_size(ControlSize::Regular)
            .variant(if s.memory_show_raw {
                ButtonVariant::Contrast
            } else {
                ButtonVariant::Outline
            })
            .pressed(s.memory_show_raw)
            .on_press(|s: &mut ObeliskApp| {
                s.memory_show_raw = !s.memory_show_raw;
            })
            .build(k)
            .key("btn-memory-toggle-raw"),
        )
        .child(
            IconButton::new(&icons::COPY)
                .control_size(ControlSize::Regular)
                .variant(IconButtonVariant::GhostMuted)
                .help("Copy memory markdown")
                .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                    tx.copy(&copy_text);
                })
                .build(k)
                .key("btn-memory-copy"),
        );

    let header = col()
        .w_full()
        .px(20.0)
        .py(14.0)
        .gap(10.0)
        .fill(k.c.layer_01)
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
        .child(
            row()
                .w_full()
                .flex_wrap()
                .gap(10.0)
                .center_y()
                .justify_between()
                .child(
                    text(mem.display_title().to_owned())
                        .font(k.ty.body_medium)
                        .color(k.c.text_strong)
                        .grow(1.0)
                        .shrink()
                        .min_w(0.0)
                        .wrap_anywhere(),
                )
                .child(actions),
        )
        .child(render_memory_contract_fields(
            mem,
            &s.selected_memory_body,
            k,
        ));

    let body_content = if s.memory_show_raw {
        CodeView::new(markdown_str)
            .language("markdown")
            .line_numbers(true)
            .wrap(true)
            .selectable(true)
            .build(k)
    } else {
        Markdown::new(markdown_str)
            .key(format!("mem-md-{}", mem.id))
            .selectable(true)
            .wrap_anywhere(true)
            .scroll_wide(true)
            .on_link_tx(|_: &mut ObeliskApp, url: &str, tx: &mut Tx| {
                let _ = tx.open_url(url);
            })
            .build(k)
    };

    let mut scroll_inner = col().w_full().px(22.0).py(18.0).gap(12.0);
    if let ResolvedMemoryBody::MissingFile { path, error } = &s.selected_memory_body {
        scroll_inner = scroll_inner.child(
            col()
                .w_full()
                .padding(10.0)
                .gap(4.0)
                .radius(k.radius.sm)
                .fill(k.c.warning.bg)
                .border(1.0, k.c.warning.border)
                .child(
                    text(format!(
                        "Local markdown file unavailable: {}",
                        path.display()
                    ))
                    .font(k.ty.mono)
                    .color(k.c.warning.fg)
                    .w_full()
                    .wrap_anywhere(),
                )
                .child(
                    text(error.clone())
                        .font(k.ty.text_xsmall)
                        .color(k.c.text_muted)
                        .w_full()
                        .wrap_anywhere(),
                ),
        );
    }
    scroll_inner = scroll_inner.child(body_content);

    col()
        .key("memory-detail-pane")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(k.c.bg_base)
        .child(header)
        .child(
            col()
                .key("memory-detail-scroll")
                .w_full()
                .grow(1.0)
                .min_h(0.0)
                .scroll(ScrollSpec {
                    stick_bottom: false,
                })
                .child(scroll_inner)
                .scroll_bar(k),
        )
}

fn render_memory_contract_fields(mem: &MemoryRecord, resolved: &ResolvedMemoryBody, k: &Kit) -> El {
    let source_desc = match resolved {
        ResolvedMemoryBody::Inline(_) => "Inline SQLite body (sync-ready)",
        ResolvedMemoryBody::FromFile { .. } => "Filesystem markdown fallback",
        ResolvedMemoryBody::MissingFile { .. } => "Missing local markdown file",
        ResolvedMemoryBody::Empty => "Empty body",
    };

    let mut meta = col()
        .w_full()
        .padding(10.0)
        .gap(5.0)
        .radius(k.radius.md)
        .fill(k.c.bg_deep)
        .border(1.0, k.c.border_weak)
        .child(kv_row("id", &mem.id, k))
        .child(kv_row(
            "updated_at",
            mem.effective_updated_at().unwrap_or("—"),
            k,
        ))
        .child(kv_row(
            "created_at",
            mem.created_at.as_deref().unwrap_or("—"),
            k,
        ))
        .child(kv_row("body_source", source_desc, k));

    if let Some(proj) = mem.project.as_deref().filter(|p| !p.is_empty()) {
        meta = meta.child(kv_row("project", proj, k));
    }
    if let Some(path) = mem.path.as_deref().filter(|p| !p.is_empty()) {
        meta = meta.child(kv_row("path", path, k));
    }
    if let Some(sid) = mem.session_id.as_deref().filter(|s| !s.is_empty()) {
        let label = match mem.session_title.as_deref().filter(|t| !t.is_empty()) {
            Some(title) => format!("{sid} ({title})"),
            None => sid.to_owned(),
        };
        meta = meta.child(kv_row("session_id", &label, k));
    }

    if mem.is_deleted() {
        meta = meta.child(
            col()
                .w_full()
                .padding(8.0)
                .gap(4.0)
                .radius(k.radius.sm)
                .fill(k.c.danger.bg)
                .border(1.0, k.c.danger.border)
                .child(
                    text(format!(
                        "deleted_at: {}",
                        mem.deleted_at.as_deref().unwrap_or("—")
                    ))
                    .font(k.ty.mono)
                    .color(k.c.danger.fg)
                    .w_full()
                    .wrap_anywhere(),
                )
                .child(
                    text(format!(
                        "deleted_reason: {}",
                        mem.deleted_reason
                            .as_deref()
                            .unwrap_or("Archived / revoked")
                    ))
                    .font(k.ty.text_xsmall)
                    .color(k.c.danger.fg)
                    .w_full()
                    .wrap_anywhere(),
                ),
        );
    }

    if !mem.anchors.is_empty() {
        let mut chips = row()
            .w_full()
            .flex_wrap()
            .gap(6.0)
            .center_y()
            .child(text("anchors:").font(k.ty.mono).color(k.c.text_faint));
        for anchor in &mem.anchors {
            let chip_label = match anchor.line {
                Some(line) => format!("{}:{line}", anchor.path),
                None => anchor.path.clone(),
            };
            chips = chips.child(
                Badge::new(chip_label)
                    .variant(BadgeVariant::Neutral)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }
        meta = meta.child(chips);
    }

    meta
}

fn kv_row(label: &str, value: &str, k: &Kit) -> El {
    row()
        .w_full()
        .gap(10.0)
        .child(
            text(format!("{label}:"))
                .font(k.ty.mono)
                .color(k.c.text_faint)
                .w(98.0),
        )
        .child(
            text(value.to_owned())
                .font(k.ty.mono)
                .color(k.c.text_base)
                .selectable(true)
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .wrap_anywhere(),
        )
}

fn hash_memory_record(mem: &MemoryRecord) -> u64 {
    let mut h = DefaultHasher::new();
    mem.id.hash(&mut h);
    mem.updated_at.hash(&mut h);
    mem.created_at.hash(&mut h);
    mem.deleted_at.hash(&mut h);
    mem.summary.hash(&mut h);
    mem.has_inline_body().hash(&mut h);
    h.finish()
}
