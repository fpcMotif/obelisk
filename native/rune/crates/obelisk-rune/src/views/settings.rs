// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use rune::{ColorScheme, El, ScrollSpec, Tx, col, row, text};
use rune_kit::{
    Badge, BadgeVariant, Button, ButtonVariant, ControlSize, Kit, ScrollBar, SegmentedControl,
};
use rune_theme_opencode::icons;

use crate::app::{ObeliskApp, index_to_scheme, scheme_to_index};
use crate::theme::{format_bytes, format_epoch_ms};

pub fn render_settings_workspace(s: &ObeliskApp, k: &Kit) -> El {
    let storage_card = render_storage_and_pragmas_card(s, k);
    let spotlight_card = render_spotlight_card(s, k);
    let health_card = render_index_health_and_build_card(s, k);
    let appearance_card = render_appearance_card(s, k);

    col()
        .key("settings-scroll")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(k.c.bg_base)
        .scroll(ScrollSpec {
            stick_bottom: false,
        })
        .child(
            col()
                .key("settings-content")
                .w_full()
                .max_w(900.0)
                .self_center()
                .px(24.0)
                .py(20.0)
                .gap(16.0)
                .child(
                    col()
                        .w_full()
                        .gap(4.0)
                        .child(
                            text("Settings & Local Index Control")
                                .font(k.ty.body_medium)
                                .color(k.c.text_strong),
                        )
                        .child(
                            text("Read-only WAL SQLite viewer configuration, macOS Spotlight exclusion, and on-demand index rebuilds.")
                                .font(k.ty.text_small)
                                .color(k.c.text_muted)
                                .w_full()
                                .wrap_anywhere(),
                        ),
                )
                .child(storage_card)
                .child(spotlight_card)
                .child(health_card)
                .child(appearance_card),
        )
        .scroll_bar(k)
}

fn render_storage_and_pragmas_card(s: &ObeliskApp, k: &Kit) -> El {
    let db_path_str = s.paths.db_path.to_string_lossy().into_owned();
    let data_dir_str = s.paths.data_dir.to_string_lossy().into_owned();
    let settings_path_str = s.paths.settings_path.to_string_lossy().into_owned();

    let copy_db = db_path_str.clone();
    let reveal_db = if s.health.db_exists {
        db_path_str.clone()
    } else {
        data_dir_str.clone()
    };

    let db_status_badge = if s.health.db_exists {
        Badge::new(format!(
            "DB {} · WAL {}",
            format_bytes(s.health.db_size_bytes),
            format_bytes(s.health.wal_size_bytes)
        ))
        .variant(BadgeVariant::Success)
        .mono()
        .non_live()
        .build(k)
    } else {
        Badge::new("Database Missing")
            .variant(BadgeVariant::Warning)
            .mono()
            .non_live()
            .build(k)
    };

    let (busy_ms, cache_kib, temp_label, mmap_label) = match &s.pragmas {
        Some(p) => (
            p.busy_timeout_ms,
            p.cache_size_kib,
            if p.temp_store == 2 {
                "MEMORY"
            } else {
                "DEFAULT"
            },
            format_bytes(p.mmap_size_bytes.max(0) as u64),
        ),
        None => (250, -16_000, "MEMORY", "256 MiB".to_owned()),
    };

    let pragma_badges = row()
        .w_full()
        .flex_wrap()
        .gap(6.0)
        .child(
            Badge::new("query_only = ON")
                .variant(BadgeVariant::Accent)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("busy_timeout = {busy_ms}"))
                .variant(BadgeVariant::Neutral)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("cache_size = {cache_kib}"))
                .variant(BadgeVariant::Neutral)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("temp_store = {temp_label}"))
                .variant(BadgeVariant::Neutral)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!("mmap_size = {mmap_label}"))
                .variant(BadgeVariant::Neutral)
                .mono()
                .non_live()
                .build(k),
        )
        .child(
            Badge::new(format!(
                "pcache heap = {}",
                format_bytes(s.cache_used_bytes.max(0) as u64)
            ))
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k),
        );

    let actions = row()
        .w_full()
        .flex_wrap()
        .gap(8.0)
        .center_y()
        .child(
            Button::new("Copy DB Path")
                .control_size(ControlSize::Regular)
                .variant(ButtonVariant::Outline)
                .icon(&icons::COPY)
                .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                    tx.copy(&copy_db);
                })
                .build(k)
                .key("btn-copy-db-path"),
        )
        .child(
            Button::new("Reveal in Finder")
                .control_size(ControlSize::Regular)
                .variant(ButtonVariant::Outline)
                .icon(&icons::FOLDER)
                .on_press(move |_: &mut ObeliskApp, tx: &mut Tx| {
                    let _ = tx.reveal_path(&reveal_db);
                })
                .build(k)
                .key("btn-reveal-db-path"),
        )
        .child(
            Button::new("Trim Idle Memory")
                .control_size(ControlSize::Regular)
                .variant(ButtonVariant::GhostMuted)
                .on_press(|s: &mut ObeliskApp| {
                    s.request_trim_memory(true);
                })
                .build(k)
                .key("btn-trim-memory"),
        );

    settings_section_shell(
        "Storage Layout & Read-Only WAL Pragmas",
        Some(db_status_badge),
        k,
    )
    .child(settings_kv("layout", s.paths.layout.label(), k))
    .child(settings_kv("db_path", &db_path_str, k))
    .child(settings_kv("data_dir", &data_dir_str, k))
    .child(settings_kv("settings_path", &settings_path_str, k))
    .child(pragma_badges)
    .child(actions)
}

fn render_spotlight_card(s: &ObeliskApp, k: &Kit) -> El {
    let marker_path = s.paths.spotlight_marker_path.to_string_lossy().into_owned();
    let active = s.health.spotlight_excluded;

    let badge = if active {
        Badge::new("Active")
            .variant(BadgeVariant::Success)
            .mono()
            .non_live()
            .build(k)
    } else {
        Badge::new("Not configured")
            .variant(BadgeVariant::Warning)
            .mono()
            .non_live()
            .build(k)
    };

    let mut card = settings_section_shell("macOS Spotlight Exclusion", Some(badge), k)
        .child(
            text("Creates `.metadata_never_index` in your Obelisk data directory so Spotlight (`mds_stores`) does not scan active SQLite `-wal` and `-shm` files.")
                .font(k.ty.text_small)
                .color(k.c.text_muted)
                .w_full()
                .wrap_anywhere(),
        )
        .child(settings_kv("marker_path", &marker_path, k))
        .child(
            row()
                .w_full()
                .flex_wrap()
                .gap(8.0)
                .center_y()
                .child(
                    Button::new("Create .metadata_never_index")
                        .control_size(ControlSize::Regular)
                        .variant(if active {
                            ButtonVariant::Outline
                        } else {
                            ButtonVariant::Contrast
                        })
                        .icon(&icons::SHIELD)
                        .on_press(|s: &mut ObeliskApp| {
                            s.create_spotlight_marker();
                        })
                        .build(k)
                        .key("btn-create-spotlight-marker"),
                ),
        );

    if let Some(note) = &s.spotlight_status_note {
        card = card.child(
            text(note.clone())
                .font(k.ty.mono)
                .color(k.c.text_muted)
                .w_full()
                .wrap_anywhere(),
        );
    }

    card
}

fn render_index_health_and_build_card(s: &ObeliskApp, k: &Kit) -> El {
    let daemon_badge = if s.health.daemon_active {
        Badge::new("Daemon Active")
            .variant(BadgeVariant::Success)
            .mono()
            .non_live()
            .build(k)
    } else {
        Badge::new("Daemon Idle")
            .variant(BadgeVariant::Subtle)
            .mono()
            .non_live()
            .build(k)
    };

    let rebuild_btn = Button::new(if s.rebuilding {
        "Rebuilding…"
    } else {
        "Trigger obelisk --build"
    })
    .control_size(ControlSize::Regular)
    .variant(if s.rebuilding {
        ButtonVariant::Outline
    } else {
        ButtonVariant::Contrast
    })
    .icon(&icons::REFRESH)
    .disabled(s.rebuilding)
    .on_press(|s: &mut ObeliskApp, tx: &mut Tx| {
        s.trigger_rebuild_index(tx);
    })
    .build(k)
    .key("btn-rebuild-index");

    let mut card = settings_section_shell("Index Health & Build", Some(daemon_badge), k)
        .child(settings_kv(
            "last_build",
            &format_epoch_ms(s.health.last_build_ms),
            k,
        ))
        .child(settings_kv(
            "app_last_successful_build",
            &format_epoch_ms(s.health.app_last_successful_build_ms),
            k,
        ))
        .child(settings_kv(
            "daemon_active",
            if s.health.daemon_active {
                "true (fresh __app_heartbeat__ < 60s)"
            } else {
                "false (read-only viewer never writes __app_heartbeat__)"
            },
            k,
        ))
        .child(settings_kv(
            "tracked_units",
            &s.health.tracked_unit_count.to_string(),
            k,
        ))
        .child(row().w_full().flex_wrap().gap(8.0).child(rebuild_btn));

    if let Some(outcome) = &s.last_build_output {
        match outcome {
            Ok(out) => {
                let bg = if out.ok {
                    k.c.success.bg
                } else {
                    k.c.danger.bg
                };
                let fg = if out.ok {
                    k.c.success.fg
                } else {
                    k.c.danger.fg
                };
                let border = if out.ok {
                    k.c.success.border
                } else {
                    k.c.danger.border
                };
                let mut box_el = col()
                    .key("build-output-banner")
                    .w_full()
                    .padding(10.0)
                    .gap(4.0)
                    .radius(k.radius.sm)
                    .fill(bg)
                    .border(1.0, border)
                    .child(
                        text(out.summary_message.clone())
                            .font(k.ty.ui_medium)
                            .color(fg)
                            .w_full()
                            .wrap_anywhere(),
                    );
                if !out.stderr.trim().is_empty() {
                    box_el = box_el.child(
                        text(out.stderr.trim().to_owned())
                            .font(k.ty.mono)
                            .color(k.c.text_muted)
                            .w_full()
                            .wrap_anywhere(),
                    );
                }
                card = card.child(box_el);
            }
            Err(err) => {
                card = card.child(
                    col()
                        .key("build-error-banner")
                        .w_full()
                        .padding(10.0)
                        .radius(k.radius.sm)
                        .fill(k.c.danger.bg)
                        .border(1.0, k.c.danger.border)
                        .child(
                            text(err.clone())
                                .font(k.ty.mono)
                                .color(k.c.danger.fg)
                                .w_full()
                                .wrap_anywhere(),
                        ),
                );
            }
        }
    }

    card
}

fn render_appearance_card(s: &ObeliskApp, k: &Kit) -> El {
    let current_label = match s.color_scheme {
        ColorScheme::System => "System",
        ColorScheme::Dark => "Dark",
        ColorScheme::Light => "Light",
    };

    let selector = SegmentedControl::new(
        &["System", "Dark", "Light"],
        Some(scheme_to_index(s.color_scheme)),
    )
    .key("settings-theme-selector")
    .fit()
    .on_pick(|s: &mut ObeliskApp, idx, tx| {
        s.set_color_scheme(index_to_scheme(idx), tx);
    })
    .build(k);

    settings_section_shell(
        "Appearance",
        Some(
            Badge::new(current_label)
                .variant(BadgeVariant::Subtle)
                .mono()
                .non_live()
                .build(k),
        ),
        k,
    )
    .child(
        text("Obelisk obsidian-violet dark palette (`#0a0b14` / `#a78bfa`) and crisp light counterpart (`#f8f9fc` / `#6d28d9`).")
            .font(k.ty.text_small)
            .color(k.c.text_muted)
            .w_full()
            .wrap_anywhere(),
    )
    .child(row().w_full().child(selector))
}

fn settings_section_shell(title: &str, trailing: Option<El>, k: &Kit) -> El {
    let mut header = row()
        .w_full()
        .flex_wrap()
        .gap(8.0)
        .center_y()
        .justify_between()
        .child(
            text(title.to_owned())
                .font(k.ty.ui_medium)
                .color(k.c.text_strong),
        );
    if let Some(t) = trailing {
        header = header.child(t);
    }

    col()
        .w_full()
        .padding(16.0)
        .gap(10.0)
        .radius(k.radius.lg)
        .fill(k.c.layer_01)
        .border(1.0, k.c.border_weak)
        .child(header)
}

fn settings_kv(label: &str, value: &str, k: &Kit) -> El {
    row()
        .w_full()
        .gap(12.0)
        .child(
            text(format!("{label}:"))
                .font(k.ty.mono)
                .color(k.c.text_faint)
                .w(216.0)
                .truncate(),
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
