// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::path::Path;

use coffee::{Node, col, rgb, row};
use obelisk_store::metadata_never_index_path;

use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_PANEL, BORDER_HAIRLINE, DIFF_ADD_BG,
    DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED, FG_PRIMARY, FG_SUBTLE, WARNING_BG, WARNING_FG,
    format_bytes, format_timestamp_short,
};
use crate::ui::{action_button, badge, label, mono_label};
use crate::viewer::Viewer;

impl Viewer {
    pub fn render_settings_tab(&self) -> Node {
        let marker_path = metadata_never_index_path(&self.paths.data_dir);
        let marker_present = self.metadata_never_index_present;
        let pragmas = self.pragmas.as_ref();

        let metric_tiles: [(&str, String); 10] = [
            (
                "read_only",
                pragmas
                    .map(|p| p.read_only.to_string())
                    .unwrap_or_else(|| "offline".to_owned()),
            ),
            (
                "journal_mode",
                pragmas
                    .map(|p| p.journal_mode.clone())
                    .unwrap_or_else(|| "—".to_owned()),
            ),
            (
                "busy_timeout_ms",
                pragmas
                    .map(|p| format!("{} ms", p.busy_timeout_ms))
                    .unwrap_or_else(|| "—".to_owned()),
            ),
            (
                "cache_size",
                pragmas
                    .map(|p| format!("{} (~16 MiB)", p.cache_size))
                    .unwrap_or_else(|| "—".to_owned()),
            ),
            (
                "temp_store",
                pragmas
                    .map(|p| format!("{} (MEMORY)", p.temp_store))
                    .unwrap_or_else(|| "—".to_owned()),
            ),
            (
                "mmap_size",
                pragmas
                    .map(|p| {
                        format!(
                            "{} ({})",
                            p.mmap_size,
                            format_bytes(p.mmap_size.max(0) as u64)
                        )
                    })
                    .unwrap_or_else(|| "—".to_owned()),
            ),
            ("db_bytes", format_bytes(self.stats.db_bytes)),
            ("wal_bytes", format_bytes(self.stats.wal_bytes)),
            (
                "sessions (total / titled / quiet)",
                format!(
                    "{} / {} / {}",
                    self.stats.total_sessions,
                    self.stats.titled_sessions,
                    self.stats.quiet_sessions
                ),
            ),
            (
                "memories (active / archived)",
                format!(
                    "{} / {}",
                    self.stats.active_memories, self.stats.archived_memories
                ),
            ),
        ];

        col()
            .key("settings")
            .grow()
            .min_w(0)
            .h_full()
            .scroll_y()
            .indicators()
            .bg(rgb(BG_APP))
            .p(20)
            .gap(16)
            .when(self.status_notice.is_some(), |n| {
                let msg = self.status_notice.as_deref().unwrap_or_default();
                n.child(
                    row()
                        .key("settings-notice")
                        .shrink(0.0)
                        .w_full()
                        .px(12)
                        .py(8)
                        .gap(12)
                        .items_center()
                        .justify_between()
                        .rounded(6)
                        .bg(rgb(BG_PANEL))
                        .border(1, rgb(ACCENT))
                        .child(label(msg, 12.0, FG_PRIMARY).grow().min_w(0))
                        .child(
                            action_button("dismiss-settings-notice", "Dismiss", false)
                                .on_click(|v: &mut Viewer, _, _| v.status_notice = None),
                        ),
                )
            })
            // 1. Storage Layout & Paths
            .child(
                col()
                    .shrink(0.0)
                    .w_full()
                    .p(16)
                    .gap(12)
                    .rounded(8)
                    .bg(rgb(BG_PANEL))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        row()
                            .w_full()
                            .items_center()
                            .justify_between()
                            .gap(12)
                            .child(label("Storage Layout & Paths", 14.0, FG_PRIMARY).weight(600))
                            .child(badge(
                                format!("layout: {}", self.paths.layout.as_str()),
                                ACCENT_SOFT_BG,
                                ACCENT,
                            )),
                    )
                    .child(
                        col()
                            .w_full()
                            .p(12)
                            .gap(6)
                            .rounded(6)
                            .bg(rgb(BG_CODE))
                            .border(1, rgb(BORDER_HAIRLINE))
                            .child(settings_path_row(
                                "db_path",
                                &self.db_path,
                                Some("reveal-db-path"),
                            ))
                            .child(settings_path_row(
                                "data_dir",
                                &self.paths.data_dir,
                                Some("reveal-data-dir"),
                            ))
                            .child(settings_path_row(
                                "config_dir",
                                &self.paths.config_dir,
                                None,
                            ))
                            .child(settings_path_row(
                                "settings_path",
                                &self.paths.settings_path,
                                Some("reveal-settings-path"),
                            ))
                            .child(settings_path_row(
                                "writer_lock_path",
                                &self.paths.writer_lock_path,
                                None,
                            )),
                    ),
            )
            // 2. Spotlight WAL Protection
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
                            .wrap()
                            .items_center()
                            .justify_between()
                            .gap(12)
                            .child(
                                col()
                                    .grow()
                                    .min_w(200)
                                    .gap(4)
                                    .child(
                                        label("Spotlight WAL Protection", 14.0, FG_PRIMARY)
                                            .weight(600),
                                    )
                                    .child(mono_label(marker_path.display(), 11.0, FG_SUBTLE)),
                            )
                            .child(
                                row()
                                    .shrink(0.0)
                                    .items_center()
                                    .gap(8)
                                    .child(badge(
                                        if marker_present {
                                            "Active — Spotlight excluded"
                                        } else {
                                            "Missing — Spotlight may index WAL files"
                                        },
                                        if marker_present {
                                            DIFF_ADD_BG
                                        } else {
                                            WARNING_BG
                                        },
                                        if marker_present {
                                            DIFF_ADD_FG
                                        } else {
                                            WARNING_FG
                                        },
                                    ))
                                    .child(
                                        action_button(
                                            "create-metadata-never-index-btn",
                                            "Create .metadata_never_index",
                                            true,
                                        )
                                        .on_click(|v: &mut Viewer, _, cx| {
                                            v.create_metadata_never_index(cx);
                                        }),
                                    ),
                            ),
                    ),
            )
            // 3. Read-Only WAL Pragma & Index Diagnostics
            .child(
                col()
                    .shrink(0.0)
                    .w_full()
                    .p(16)
                    .gap(12)
                    .rounded(8)
                    .bg(rgb(BG_PANEL))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        label("Read-Only WAL Pragma & Index Diagnostics", 14.0, FG_PRIMARY)
                            .weight(600),
                    )
                    .child(
                        row()
                            .w_full()
                            .wrap()
                            .gap(8)
                            .children(metric_tiles.into_iter().map(|(k, v)| {
                                col()
                                    .min_w(175)
                                    .p(10)
                                    .gap(2)
                                    .rounded(6)
                                    .bg(rgb(BG_CARD))
                                    .border(1, rgb(BORDER_HAIRLINE))
                                    .child(mono_label(k, 10.5, FG_SUBTLE))
                                    .child(mono_label(v, 12.0, FG_PRIMARY).medium())
                            })),
                    )
                    .when(!self.stats.sources.is_empty(), |n| {
                        n.child(
                            col()
                                .w_full()
                                .rounded(6)
                                .bg(rgb(BG_CODE))
                                .border(1, rgb(BORDER_HAIRLINE))
                                .child(
                                    row()
                                        .w_full()
                                        .px(12)
                                        .py(6)
                                        .border_b(1, rgb(BORDER_HAIRLINE))
                                        .child(
                                            label("Source", 10.5, FG_SUBTLE)
                                                .weight(600)
                                                .w(140)
                                                .shrink(0.0),
                                        )
                                        .child(
                                            label("Sessions", 10.5, FG_SUBTLE)
                                                .weight(600)
                                                .w(120)
                                                .shrink(0.0),
                                        )
                                        .child(
                                            label("Last Indexed", 10.5, FG_SUBTLE)
                                                .weight(600)
                                                .grow()
                                                .min_w(0),
                                        ),
                                )
                                .children(self.stats.sources.iter().enumerate().map(|(i, src)| {
                                    let is_last = i + 1 == self.stats.sources.len();
                                    row()
                                        .w_full()
                                        .px(12)
                                        .py(6)
                                        .when(!is_last, |r| r.border_b(1, rgb(BORDER_HAIRLINE)))
                                        .child(
                                            mono_label(&src.source, 11.5, ACCENT)
                                                .w(140)
                                                .shrink(0.0),
                                        )
                                        .child(
                                            mono_label(src.session_count, 11.5, FG_PRIMARY)
                                                .w(120)
                                                .shrink(0.0),
                                        )
                                        .child(
                                            mono_label(
                                                format_timestamp_short(src.last_indexed.as_deref()),
                                                11.5,
                                                FG_MUTED,
                                            )
                                            .grow()
                                            .min_w(0),
                                        )
                                })),
                        )
                    }),
            )
            // 4. Index Maintenance
            .child(
                col()
                    .shrink(0.0)
                    .w_full()
                    .p(16)
                    .gap(12)
                    .rounded(8)
                    .bg(rgb(BG_PANEL))
                    .border(1, rgb(BORDER_HAIRLINE))
                    .child(
                        row()
                            .w_full()
                            .items_center()
                            .justify_between()
                            .gap(12)
                            .child(
                                col()
                                    .grow()
                                    .min_w(0)
                                    .gap(2)
                                    .child(label("Index Maintenance", 14.0, FG_PRIMARY).weight(600))
                                    .child(label(
                                        "Dispatches `obelisk --build` asynchronously while keeping this Coffee client strictly read-only.",
                                        11.5,
                                        FG_MUTED,
                                    )),
                            )
                            .child(
                                action_button(
                                    "settings-run-obelisk-build",
                                    if self.build_in_progress {
                                        "Running obelisk --build…"
                                    } else {
                                        "Run obelisk --build"
                                    },
                                    true,
                                )
                                .on_click(|v: &mut Viewer, _, cx| v.run_obelisk_build_async(cx)),
                            ),
                    )
                    .child(self.last_build_result.as_ref().map(|res| {
                        col()
                            .key("build-result-card")
                            .w_full()
                            .p(12)
                            .gap(6)
                            .rounded(6)
                            .bg(rgb(BG_CODE))
                            .border(1, rgb(BORDER_HAIRLINE))
                            .child(
                                row()
                                    .w_full()
                                    .items_center()
                                    .justify_between()
                                    .gap(8)
                                    .child(badge(
                                        if res.succeeded {
                                            format!("Succeeded (exit {:?})", res.exit_code)
                                        } else {
                                            format!("Failed (exit {:?})", res.exit_code)
                                        },
                                        if res.succeeded {
                                            DIFF_ADD_BG
                                        } else {
                                            DIFF_DEL_BG
                                        },
                                        if res.succeeded {
                                            DIFF_ADD_FG
                                        } else {
                                            DIFF_DEL_FG
                                        },
                                    ))
                                    .child(mono_label(
                                        format!("{} · {} ms", res.command, res.duration_ms),
                                        11.0,
                                        FG_SUBTLE,
                                    )),
                            )
                            .when(!res.stdout.trim().is_empty(), |n| {
                                n.child(mono_label(res.stdout.trim(), 11.0, FG_PRIMARY).pt(4))
                            })
                            .when(!res.stderr.trim().is_empty(), |n| {
                                n.child(mono_label(res.stderr.trim(), 11.0, DIFF_DEL_FG).pt(4))
                            })
                    })),
            )
    }
}

fn settings_path_row(name: &str, path: &Path, reveal_key: Option<&'static str>) -> Node {
    let mut r = row()
        .w_full()
        .items_center()
        .justify_between()
        .gap(12)
        .py(2)
        .child(mono_label(name, 11.5, FG_SUBTLE).w(135).shrink(0.0))
        .child(
            mono_label(path.display(), 11.5, FG_PRIMARY)
                .grow()
                .min_w(0)
                .truncate(),
        );
    if let Some(btn_key) = reveal_key {
        let btn_path = path.to_path_buf();
        r = r.child(action_button(btn_key, "Reveal", false).on_click(
            move |v: &mut Viewer, _, _| {
                v.reveal_filesystem_path(&btn_path);
            },
        ));
    }
    r
}
