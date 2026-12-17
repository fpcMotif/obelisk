// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::borrow::Cow;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};

use obelisk_store::{FtsSearchHit, SessionSummaryRow};
use rune::{
    Cursor, El, GrowthSpec, Key, KeyEvent, ScrollSpec, Tx, col, el, memo, row, spacer, text,
};
use rune_kit::{
    Badge, BadgeVariant, Button, ButtonVariant, ControlSize, Kit, ScrollBar, Select,
    SelectAppearance, SelectOption, TextInput,
};
use rune_theme_opencode::icons;

use crate::app::{ActiveTab, ObeliskApp};
use crate::theme::{
    format_short_timestamp, obelisk_tokens, provider_brand_color, render_provider_badge,
    session_age_bar,
};
use crate::views::timeline::render_timeline_pane;

pub fn render_sessions_workspace(s: &ObeliskApp, k: &Kit, layer: &mut Vec<El>) -> El {
    let left_pane = render_catalogue_sidebar(s, k, layer);
    let right_pane = render_timeline_pane(s, k);

    row()
        .key("catalogue-split")
        .w_full()
        .h_full()
        .min_h(0.0)
        .child(
            col()
                .w(380.0)
                .h_full()
                .min_h(0.0)
                .border_sides([0.0, 1.0, 0.0, 0.0], k.c.border_weak)
                .child(left_pane),
        )
        .child(
            col()
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .h_full()
                .min_h(0.0)
                .child(right_pane),
        )
}

fn render_catalogue_sidebar(s: &ObeliskApp, k: &Kit, layer: &mut Vec<El>) -> El {
    let tok = obelisk_tokens(k.dark);

    let search_box = TextInput::new(&s.search_edit)
        .width(None)
        .label("Search sessions")
        .placeholder("Search messages, tools, or titles…")
        .leading_icon(&icons::MAGNIFYING_GLASS)
        .clear_button()
        .clear_button_label("Clear search")
        .on_key_preview(|s: &mut ObeliskApp, ev: &KeyEvent, tx| {
            if ev.key == Key::Escape && !s.search_edit.text.is_empty() {
                s.clear_catalogue_search(tx);
                return true;
            }
            false
        })
        .on_edit(|s: &mut ObeliskApp| &mut s.search_edit)
        .on_change(|s: &mut ObeliskApp, tx| {
            s.on_catalogue_search_changed(tx);
        })
        .on_action(|s: &mut ObeliskApp, tx| {
            s.clear_catalogue_search(tx);
        })
        .build(k)
        .key("catalogue-search");

    // Project dropdown filter
    let mut project_opts = Vec::with_capacity(s.catalogue.projects.len() + 1);
    project_opts.push(SelectOption::new("__all__", "All projects"));
    for p in &s.catalogue.projects {
        project_opts.push(
            SelectOption::new(p.project.clone(), p.display_label.clone())
                .detail(p.session_count.to_string()),
        );
    }
    if s.selected_project != "__all__"
        && !s
            .catalogue
            .projects
            .iter()
            .any(|p| p.project == s.selected_project)
    {
        project_opts.push(SelectOption::new(
            s.selected_project.clone(),
            s.selected_project.clone(),
        ));
    }

    let project_filter = Select::options("project-filter", project_opts)
        .label("Filter by project")
        .appearance(SelectAppearance::Field)
        .fill()
        .current(Some(s.selected_project.as_str()))
        .open_state(&s.project_select, |s: &mut ObeliskApp| {
            &mut s.project_select
        })
        .on_choose(|s: &mut ObeliskApp, id: &str, tx| {
            s.set_project_filter(id, tx);
        })
        .build(k, layer);

    // Source filter pills (`source-pill-all` + dynamic `source-pill-{src}`)
    let all_active = s.selected_source.is_none();
    let mut source_pills = row().w_full().flex_wrap().gap(5.0).child(
        Button::new("All")
            .control_size(ControlSize::Small)
            .variant(if all_active {
                ButtonVariant::Contrast
            } else {
                ButtonVariant::GhostMuted
            })
            .pressed(all_active)
            .on_press(|s: &mut ObeliskApp, tx: &mut Tx| s.set_source_filter(None, tx))
            .build(k)
            .key("source-pill-all"),
    );

    for src in &s.catalogue.sources {
        let src_id = src.source.clone();
        let active = s.selected_source.as_deref() == Some(src_id.as_str());
        let dot_color = provider_brand_color(&src_id);
        let label = format!("{} · {}", src_id, src.session_count);
        let pill_key = format!("source-pill-{src_id}");
        source_pills = source_pills.child(
            Button::new(label)
                .control_size(ControlSize::Small)
                .variant(if active {
                    ButtonVariant::Contrast
                } else {
                    ButtonVariant::GhostMuted
                })
                .leading(el().size(6.0, 6.0).radius(3.0).fill(dot_color))
                .pressed(active)
                .on_press(move |s: &mut ObeliskApp, tx: &mut Tx| {
                    s.set_source_filter(Some(src_id.clone()), tx);
                })
                .build(k)
                .key(pill_key),
        );
    }

    // Quiet toggle + Sort toggle bar
    let quiet_label = format!("Show untitled ({})", s.catalogue.quiet_count);
    let quiet_btn = Button::new(quiet_label)
        .control_size(ControlSize::Small)
        .variant(if s.include_quiet {
            ButtonVariant::Contrast
        } else {
            ButtonVariant::GhostMuted
        })
        .pressed(s.include_quiet)
        .on_press(|s: &mut ObeliskApp, tx: &mut Tx| s.toggle_include_quiet(tx))
        .build(k)
        .key("btn-toggle-quiet");

    let sort_label = if s.sort_desc { "Newest" } else { "Oldest" };
    let sort_btn = Button::new(sort_label)
        .control_size(ControlSize::Small)
        .variant(ButtonVariant::GhostMuted)
        .icon(&icons::CHEVRON_GRABBER_VERTICAL)
        .help("Toggle session sort direction (s)")
        .on_press(|s: &mut ObeliskApp, tx: &mut Tx| s.toggle_sort_direction(tx))
        .build(k)
        .key("btn-toggle-sort");

    let controls_row = row()
        .w_full()
        .flex_wrap()
        .gap(6.0)
        .center_y()
        .justify_between()
        .child(quiet_btn)
        .child(sort_btn);

    let mut sidebar = col()
        .key("catalogue-pane")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(tok.sidebar_bg)
        .child(
            col()
                .w_full()
                .px(12.0)
                .py(10.0)
                .gap(8.0)
                .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
                .child(search_box)
                .child(project_filter)
                .child(source_pills)
                .child(controls_row),
        );

    let has_active_query = !s.search_edit.text.trim().is_empty();
    if has_active_query && !s.catalogue.fts_hits.is_empty() {
        sidebar = sidebar.child(render_fts_hits_panel(&s.catalogue.fts_hits, k));
    }

    let body = if s.catalogue.db_missing {
        render_missing_db_state(&s.paths.db_path.to_string_lossy(), k)
    } else if s.catalogue.sessions.is_empty() {
        render_empty_catalogue_state(s.has_active_catalogue_filters(), k)
    } else {
        render_virtual_session_list(s, k)
    };

    sidebar.child(body)
}

fn render_fts_hits_panel(hits: &[FtsSearchHit], k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let shown = hits.len().min(8);
    let mut list = col().w_full().gap(4.0);
    for hit in hits.iter().take(shown) {
        let (clean_snippet, highlighted_terms) = clean_fts_snippet(&hit.snippet);
        let session_id = hit.session_id.clone();
        let msg_uuid = hit.message_uuid.clone();
        let session_title = hit
            .session_title
            .as_deref()
            .filter(|t| !t.trim().is_empty())
            .unwrap_or("Untitled session")
            .to_owned();
        let hit_key = format!("fts-hit-{}", hit.message_uuid);

        let mut header = row()
            .w_full()
            .gap(6.0)
            .center_y()
            .child(render_provider_badge(&hit.source, k))
            .child(
                text(session_title)
                    .font(k.ty.small_medium)
                    .color(k.c.text_strong)
                    .shrink()
                    .min_w(0.0)
                    .truncate(),
            );
        if let Some(first_term) = highlighted_terms.first() {
            header = header.child(spacer()).child(
                Badge::new(first_term.clone())
                    .variant(BadgeVariant::Accent)
                    .mono()
                    .non_live()
                    .build(k),
            );
        }

        list = list.child(
            col()
                .key(hit_key)
                .w_full()
                .px(8.0)
                .py(6.0)
                .gap(3.0)
                .radius(k.radius.sm)
                .fill(k.c.layer_01)
                .hover_fill(k.c.hover)
                .border(1.0, k.c.border_weak)
                .cursor(Cursor::Pointer)
                .on_press(move |s: &mut ObeliskApp, tx: &mut Tx| {
                    s.open_session_and_focus_message(&session_id, Some(&msg_uuid), tx);
                })
                .child(header)
                .child(
                    text(clean_snippet)
                        .font(k.ty.text_xsmall)
                        .color(k.c.text_muted)
                        .w_full()
                        .wrap_anywhere(),
                ),
        );
    }

    col()
        .key("fts-hits-panel")
        .w_full()
        .max_h(184.0)
        .px(12.0)
        .py(8.0)
        .gap(6.0)
        .fill(tok.accent_soft.alpha(if k.dark { 0.35 } else { 0.5 }))
        .border_sides([0.0, 0.0, 1.0, 0.0], k.c.border_weak)
        .scroll(ScrollSpec {
            stick_bottom: false,
        })
        .child(
            row().w_full().center_y().justify_between().child(
                text(format!("FTS5 Message Matches ({})", hits.len()))
                    .font(k.ty.small_medium)
                    .color(tok.accent_bright),
            ),
        )
        .child(list)
        .scroll_bar(k)
}

/// Strips `'«'` / `'»'` (and `'\x01'` / `'\x02'`) FTS5 snippet markers cleanly while extracting
/// matched highlight tokens so raw sentinel characters never leak into visible text.
pub fn clean_fts_snippet(raw: &str) -> (String, Vec<String>) {
    let mut clean = String::with_capacity(raw.len());
    let mut highlights: Vec<String> = Vec::new();
    let mut current_term = String::new();
    let mut inside = false;

    for ch in raw.chars() {
        match ch {
            '«' | '\x01' => {
                inside = true;
                current_term.clear();
            }
            '»' | '\x02' => {
                if inside && !current_term.trim().is_empty() {
                    let term = current_term.trim().to_owned();
                    if !highlights.contains(&term) {
                        highlights.push(term);
                    }
                }
                inside = false;
                current_term.clear();
            }
            '\n' | '\r' | '\t' => {
                if inside {
                    current_term.push(' ');
                }
                if !clean.ends_with(' ') {
                    clean.push(' ');
                }
            }
            other => {
                if inside {
                    current_term.push(other);
                }
                clean.push(other);
            }
        }
    }

    (clean.trim().to_owned(), highlights)
}

fn render_virtual_session_list(s: &ObeliskApp, k: &Kit) -> El {
    let kit = k.clone();
    let now_ms = s.reference_now_ms;

    col()
        .key("catalogue-scroll")
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec {
            stick_bottom: false,
        })
        .child(
            col()
                .key("catalogue-rows")
                .w_full()
                .px(8.0)
                .py(6.0)
                .gap(4.0)
                .growth(GrowthSpec::default())
                .virtual_rows_version((s.catalogue_revision, k.dark))
                .virtual_selected_row(s.selected_session_row_key.as_deref())
                .virtual_rows(
                    s.catalogue.sessions.len(),
                    68.0,
                    |s: &ObeliskApp, i| Cow::Borrowed(s.session_row_keys[i].as_str()),
                    move |s: &ObeliskApp, i| {
                        let item = &s.catalogue.sessions[i];
                        let selected = s.selected_session_id.as_deref() == Some(item.id.as_str());
                        let id = item.id.clone();
                        let row_hash = hash_session_row(item);
                        memo(&item.id, (row_hash, selected, kit.dark), || {
                            render_session_row(item, selected, now_ms, &kit).on_press(
                                move |s: &mut ObeliskApp, tx: &mut Tx| {
                                    s.select_session(&id, tx);
                                },
                            )
                        })
                    },
                ),
        )
        .scroll_bar(k)
}

fn render_session_row(item: &SessionSummaryRow, selected: bool, now_ms: f64, k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let (bar_h, bar_color) = session_age_bar(item.effective_timestamp(), now_ms);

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

    let title_color = if item.is_quiet {
        k.c.text_muted
    } else if selected {
        k.c.text_strong
    } else {
        k.c.text_base
    };

    let mut meta_row = row()
        .w_full()
        .gap(6.0)
        .center_y()
        .child(render_provider_badge(&item.source, k))
        .child(
            text(item.project_label())
                .font(k.ty.mono)
                .color(k.c.text_muted)
                .shrink()
                .min_w(0.0)
                .truncate(),
        );

    if let Some(branch) = item.git_branch.as_deref().filter(|b| !b.is_empty()) {
        meta_row = meta_row.child(
            text(format!("⎇ {branch}"))
                .font(k.ty.mono)
                .color(k.c.text_faint)
                .shrink()
                .min_w(0.0)
                .truncate(),
        );
    }

    meta_row = meta_row.child(spacer()).child(
        text(format!("{}m", item.message_count))
            .font(k.ty.mono)
            .color(k.c.text_faint),
    );

    row()
        .w_full()
        .min_h(64.0)
        .px(8.0)
        .py(7.0)
        .gap(8.0)
        .radius(k.radius.md)
        .fill(bg)
        .hover_fill(if selected { tok.accent_soft } else { k.c.hover })
        .border(1.0, border_col)
        .cursor(Cursor::Pointer)
        .child(
            // 3px Obelisk logarithmic session age bar anchored to bottom
            col()
                .w(3.0)
                .h(38.0)
                .justify_end()
                .self_center()
                .child(el().w(3.0).h(bar_h).radius(1.5).fill(bar_color)),
        )
        .child(
            col()
                .grow(1.0)
                .shrink()
                .min_w(0.0)
                .gap(5.0)
                .child(
                    row()
                        .w_full()
                        .gap(6.0)
                        .center_y()
                        .child(
                            text(item.display_title().to_owned())
                                .font(k.ty.ui_medium)
                                .color(title_color)
                                .grow(1.0)
                                .shrink()
                                .min_w(0.0)
                                .truncate(),
                        )
                        .child(
                            text(format_short_timestamp(item.effective_timestamp()))
                                .font(k.ty.mono)
                                .color(k.c.text_faint),
                        ),
                )
                .child(meta_row),
        )
}

fn render_missing_db_state(db_path: &str, k: &Kit) -> El {
    col()
        .key("catalogue-missing-db")
        .w_full()
        .grow(1.0)
        .padding(20.0)
        .gap(10.0)
        .justify_center()
        .child(
            text("No Obelisk index found")
                .font(k.ty.body_medium)
                .color(k.c.text_strong),
        )
        .child(
            text(format!(
                "Read-only viewer did not find an existing database at {db_path}. Run `obelisk --build` from Settings to build your local index."
            ))
            .font(k.ty.text_small)
            .color(k.c.text_muted)
            .w_full()
            .wrap_anywhere(),
        )
        .child(
            row().child(
                Button::new("Open Settings")
                    .control_size(ControlSize::Regular)
                    .variant(ButtonVariant::Contrast)
                    .on_press(|s: &mut ObeliskApp, tx: &mut Tx| s.set_active_tab(ActiveTab::Settings, tx))
                    .build(k)
                    .key("btn-missing-db-open-settings"),
            ),
        )
}

fn render_empty_catalogue_state(has_filters: bool, k: &Kit) -> El {
    let mut box_el = col()
        .key("catalogue-empty")
        .w_full()
        .grow(1.0)
        .padding(20.0)
        .gap(10.0)
        .justify_center()
        .child(
            text(if has_filters {
                "No sessions match current filters"
            } else {
                "No sessions indexed yet"
            })
            .font(k.ty.body_medium)
            .color(k.c.text_strong)
            .w_full()
            .wrap_anywhere(),
        )
        .child(
            text("Try clearing active search terms, enabling untitled sessions, or selecting All projects.")
                .font(k.ty.text_small)
                .color(k.c.text_muted)
                .w_full()
                .wrap_anywhere(),
        );

    if has_filters {
        box_el = box_el.child(
            row().child(
                Button::new("Reset filters")
                    .control_size(ControlSize::Small)
                    .variant(ButtonVariant::Outline)
                    .on_press(|s: &mut ObeliskApp, tx: &mut Tx| s.reset_catalogue_filters(tx))
                    .build(k)
                    .key("btn-reset-catalogue-filters"),
            ),
        );
    }

    box_el
}

fn hash_session_row(item: &SessionSummaryRow) -> u64 {
    let mut h = DefaultHasher::new();
    item.title.hash(&mut h);
    item.ended_at.hash(&mut h);
    item.started_at.hash(&mut h);
    item.message_count.hash(&mut h);
    item.git_branch.hash(&mut h);
    item.source.hash(&mut h);
    item.is_quiet.hash(&mut h);
    h.finish()
}
