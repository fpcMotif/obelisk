// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::path::PathBuf;

use gpui::{Context, ElementId, FontWeight, SharedString, div, prelude::*, px, rgb};
use obelisk_store::metadata_never_index_path;

use crate::app_view::AppView;
use crate::theme::{
    ACCENT, ACCENT_SOFT_BG, BG_APP, BG_CARD, BG_CODE, BG_HOVER, BG_PANEL, BORDER_HAIRLINE,
    DIFF_ADD_BG, DIFF_ADD_FG, DIFF_DEL_BG, DIFF_DEL_FG, FG_MUTED, FG_PRIMARY, FG_SUBTLE,
    WARNING_BG, WARNING_FG, format_bytes, format_timestamp_short, mono_font_family,
};

impl AppView {
    pub fn render_settings_tab(&mut self, cx: &mut Context<Self>) -> impl IntoElement {
        let mono = mono_font_family();
        let notice = self.status_notice.clone();
        let layout_str = self.paths.layout.as_str().to_string();
        let db_path = self.db_path.clone();
        let data_dir = self.paths.data_dir.clone();
        let config_dir = self.paths.config_dir.clone();
        let settings_path = self.paths.settings_path.clone();
        let writer_lock_path = self.paths.writer_lock_path.clone();

        let marker_path = metadata_never_index_path(&self.paths.data_dir);
        let marker_present = self.metadata_never_index_present;
        let pragmas = self.pragmas.clone();
        let stats = self.stats.clone();
        let build_running = self.build_in_progress;
        let last_build = self.last_build_result.clone();

        div()
            .id("settings-scroll")
            .flex()
            .flex_col()
            .flex_1()
            .w_full()
            .h_full()
            .overflow_y_scroll()
            .bg(rgb(BG_APP))
            .p_5()
            .gap_4()
            .when_some(notice, |el, msg| {
                el.child(
                    div()
                        .flex()
                        .flex_row()
                        .items_center()
                        .justify_between()
                        .px_3p5()
                        .py_2()
                        .rounded_md()
                        .bg(rgb(BG_PANEL))
                        .border_1()
                        .border_color(rgb(ACCENT))
                        .text_size(px(12.))
                        .text_color(rgb(FG_PRIMARY))
                        .child(msg)
                        .child(
                            div()
                                .id("dismiss-settings-notice")
                                .px_2()
                                .cursor_pointer()
                                .text_size(px(11.))
                                .text_color(rgb(FG_MUTED))
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.status_notice = None;
                                    cx.notify();
                                }))
                                .child("Dismiss"),
                        ),
                )
            })
            // 1. Storage Layout & Paths Card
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
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_size(px(14.))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                                    .child("Storage Layout & Paths"),
                            )
                            .child(
                                div()
                                    .px_2()
                                    .py(px(2.))
                                    .rounded_sm()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .font_family(mono)
                                    .text_size(px(11.))
                                    .text_color(rgb(ACCENT))
                                    .child(format!("layout: {layout_str}")),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1p5()
                            .p_3()
                            .rounded_md()
                            .bg(rgb(BG_CODE))
                            .border_1()
                            .border_color(rgb(BORDER_HAIRLINE))
                            .child(self.render_path_row(
                                "db_path",
                                db_path.clone(),
                                Some(("reveal-db-path", db_path)),
                                cx,
                            ))
                            .child(self.render_path_row(
                                "data_dir",
                                data_dir.clone(),
                                Some(("reveal-data-dir", data_dir)),
                                cx,
                            ))
                            .child(self.render_path_row("config_dir", config_dir, None, cx))
                            .child(self.render_path_row(
                                "settings_path",
                                settings_path.clone(),
                                Some(("reveal-settings-path", settings_path)),
                                cx,
                            ))
                            .child(self.render_path_row(
                                "writer_lock_path",
                                writer_lock_path,
                                None,
                                cx,
                            )),
                    ),
            )
            // 2. Spotlight WAL Protection Card
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2p5()
                    .p_4()
                    .rounded_lg()
                    .bg(rgb(BG_PANEL))
                    .border_1()
                    .border_color(rgb(BORDER_HAIRLINE))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .items_center()
                            .justify_between()
                            .gap_3()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_1()
                                    .child(
                                        div()
                                            .text_size(px(14.))
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_color(rgb(FG_PRIMARY))
                                            .child("Spotlight WAL Protection"),
                                    )
                                    .child(
                                        div()
                                            .font_family(mono)
                                            .text_size(px(11.))
                                            .text_color(rgb(FG_SUBTLE))
                                            .child(marker_path.display().to_string()),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .flex_row()
                                    .items_center()
                                    .gap_2()
                                    .child(
                                        div()
                                            .px_2p5()
                                            .py_1()
                                            .rounded_sm()
                                            .bg(if marker_present {
                                                rgb(DIFF_ADD_BG)
                                            } else {
                                                rgb(WARNING_BG)
                                            })
                                            .text_size(px(11.))
                                            .font_weight(FontWeight::MEDIUM)
                                            .text_color(if marker_present {
                                                rgb(DIFF_ADD_FG)
                                            } else {
                                                rgb(WARNING_FG)
                                            })
                                            .child(if marker_present {
                                                "Active — Spotlight excluded"
                                            } else {
                                                "Missing — Spotlight may index WAL files"
                                            }),
                                    )
                                    .child(
                                        div()
                                            .id("create-metadata-never-index-btn")
                                            .px_2p5()
                                            .py_1()
                                            .rounded_md()
                                            .cursor_pointer()
                                            .bg(rgb(BG_CARD))
                                            .border_1()
                                            .border_color(rgb(BORDER_HAIRLINE))
                                            .hover(|s| s.bg(rgb(BG_HOVER)))
                                            .text_size(px(11.5))
                                            .text_color(rgb(FG_PRIMARY))
                                            .on_click(cx.listener(|this, _, _, cx| {
                                                this.create_metadata_never_index(cx);
                                            }))
                                            .child("Create .metadata_never_index"),
                                    ),
                            ),
                    ),
            )
            // 3. Read-Only WAL Pragma & Index Diagnostics Card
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
                            .text_size(px(14.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(FG_PRIMARY))
                            .child("Read-Only WAL Pragma & Index Diagnostics"),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .flex_wrap()
                            .gap_2()
                            .children(
                                [
                                    (
                                        "read_only",
                                        pragmas
                                            .as_ref()
                                            .map(|p| p.read_only.to_string())
                                            .unwrap_or_else(|| "offline".into()),
                                    ),
                                    (
                                        "journal_mode",
                                        pragmas
                                            .as_ref()
                                            .map(|p| p.journal_mode.clone())
                                            .unwrap_or_else(|| "—".into()),
                                    ),
                                    (
                                        "busy_timeout_ms",
                                        pragmas
                                            .as_ref()
                                            .map(|p| format!("{} ms", p.busy_timeout_ms))
                                            .unwrap_or_else(|| "—".into()),
                                    ),
                                    (
                                        "cache_size",
                                        pragmas
                                            .as_ref()
                                            .map(|p| format!("{} (~16 MiB)", p.cache_size))
                                            .unwrap_or_else(|| "—".into()),
                                    ),
                                    (
                                        "temp_store",
                                        pragmas
                                            .as_ref()
                                            .map(|p| format!("{} (MEMORY)", p.temp_store))
                                            .unwrap_or_else(|| "—".into()),
                                    ),
                                    (
                                        "mmap_size",
                                        pragmas
                                            .as_ref()
                                            .map(|p| {
                                                format!(
                                                    "{} ({})",
                                                    p.mmap_size,
                                                    format_bytes(p.mmap_size.max(0) as u64)
                                                )
                                            })
                                            .unwrap_or_else(|| "—".into()),
                                    ),
                                    ("db_bytes", format_bytes(stats.db_bytes)),
                                    ("wal_bytes", format_bytes(stats.wal_bytes)),
                                    (
                                        "sessions (total / titled / quiet)",
                                        format!(
                                            "{} / {} / {}",
                                            stats.total_sessions,
                                            stats.titled_sessions,
                                            stats.quiet_sessions
                                        ),
                                    ),
                                    (
                                        "memories (active / archived)",
                                        format!(
                                            "{} / {}",
                                            stats.active_memories, stats.archived_memories
                                        ),
                                    ),
                                ]
                                .into_iter()
                                .map(|(k, v)| {
                                    div()
                                        .flex()
                                        .flex_col()
                                        .gap_0p5()
                                        .min_w(px(175.))
                                        .px_3()
                                        .py_2()
                                        .rounded_md()
                                        .bg(rgb(BG_CARD))
                                        .border_1()
                                        .border_color(rgb(BORDER_HAIRLINE))
                                        .child(
                                            div()
                                                .font_family(mono)
                                                .text_size(px(10.5))
                                                .text_color(rgb(FG_SUBTLE))
                                                .child(k),
                                        )
                                        .child(
                                            div()
                                                .font_family(mono)
                                                .text_size(px(12.))
                                                .font_weight(FontWeight::MEDIUM)
                                                .text_color(rgb(FG_PRIMARY))
                                                .child(v),
                                        )
                                }),
                            ),
                    )
                    // Per-source session breakdown table
                    .when(!stats.sources.is_empty(), |el| {
                        el.child(
                            div()
                                .flex()
                                .flex_col()
                                .rounded_md()
                                .bg(rgb(BG_CODE))
                                .border_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .child(
                                    div()
                                        .flex()
                                        .flex_row()
                                        .px_3()
                                        .py_1p5()
                                        .border_b_1()
                                        .border_color(rgb(BORDER_HAIRLINE))
                                        .text_size(px(10.5))
                                        .font_weight(FontWeight::SEMIBOLD)
                                        .text_color(rgb(FG_SUBTLE))
                                        .child(div().w(px(140.)).child("Source"))
                                        .child(div().w(px(120.)).child("Sessions"))
                                        .child(div().flex_1().child("Last Indexed")),
                                )
                                .children(stats.sources.into_iter().map(|src| {
                                    let last_ts =
                                        format_timestamp_short(src.last_indexed.as_deref());
                                    div()
                                        .flex()
                                        .flex_row()
                                        .px_3()
                                        .py_1p5()
                                        .border_b_1()
                                        .border_color(rgb(BORDER_HAIRLINE))
                                        .font_family(mono)
                                        .text_size(px(11.5))
                                        .child(
                                            div()
                                                .w(px(140.))
                                                .text_color(rgb(ACCENT))
                                                .child(src.source),
                                        )
                                        .child(
                                            div()
                                                .w(px(120.))
                                                .text_color(rgb(FG_PRIMARY))
                                                .child(src.session_count.to_string()),
                                        )
                                        .child(
                                            div()
                                                .flex_1()
                                                .text_color(rgb(FG_MUTED))
                                                .child(last_ts),
                                        )
                                })),
                        )
                    }),
            )
            // 4. Index Rebuild Card (CLI write-owner handoff)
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
                            .items_center()
                            .justify_between()
                            .gap_3()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_0p5()
                                    .child(
                                        div()
                                            .text_size(px(14.))
                                            .font_weight(FontWeight::SEMIBOLD)
                                            .text_color(rgb(FG_PRIMARY))
                                            .child("Index Rebuild (CLI Write Owner)"),
                                    )
                                    .child(
                                        div()
                                            .text_size(px(11.5))
                                            .text_color(rgb(FG_MUTED))
                                            .child(
                                                "Dispatches `obelisk --build` asynchronously while keeping this GPUI client strictly read-only.",
                                            ),
                                    ),
                            )
                            .child(
                                div()
                                    .id("settings-run-obelisk-build")
                                    .flex_shrink_0()
                                    .px_3()
                                    .py_1p5()
                                    .rounded_md()
                                    .cursor_pointer()
                                    .bg(rgb(ACCENT_SOFT_BG))
                                    .border_1()
                                    .border_color(rgb(ACCENT))
                                    .hover(|s| s.bg(rgb(BG_HOVER)))
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .text_color(rgb(FG_PRIMARY))
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.run_obelisk_build_async(cx);
                                    }))
                                    .child(if build_running {
                                        "Running obelisk --build…"
                                    } else {
                                        "Run obelisk --build"
                                    }),
                            ),
                    )
                    .when_some(last_build, |el, res| {
                        el.child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_1p5()
                                .p_3()
                                .rounded_md()
                                .bg(rgb(BG_CODE))
                                .border_1()
                                .border_color(rgb(BORDER_HAIRLINE))
                                .font_family(mono)
                                .text_size(px(11.))
                                .child(
                                    div()
                                        .flex()
                                        .flex_row()
                                        .items_center()
                                        .justify_between()
                                        .child(
                                            div()
                                                .px_1p5()
                                                .rounded_xs()
                                                .bg(if res.succeeded {
                                                    rgb(DIFF_ADD_BG)
                                                } else {
                                                    rgb(DIFF_DEL_BG)
                                                })
                                                .text_color(if res.succeeded {
                                                    rgb(DIFF_ADD_FG)
                                                } else {
                                                    rgb(DIFF_DEL_FG)
                                                })
                                                .child(if res.succeeded {
                                                    format!(
                                                        "Succeeded (exit {:?})",
                                                        res.exit_code
                                                    )
                                                } else {
                                                    format!("Failed (exit {:?})", res.exit_code)
                                                }),
                                        )
                                        .child(
                                            div()
                                                .text_color(rgb(FG_SUBTLE))
                                                .child(format!(
                                                    "{} · {} ms",
                                                    res.command, res.duration_ms
                                                )),
                                        ),
                                )
                                .when(!res.stdout.trim().is_empty(), |d| {
                                    d.child(
                                        div()
                                            .pt_1()
                                            .text_color(rgb(FG_PRIMARY))
                                            .child(res.stdout.trim().to_string()),
                                    )
                                })
                                .when(!res.stderr.trim().is_empty(), |d| {
                                    d.child(
                                        div()
                                            .pt_1()
                                            .text_color(rgb(DIFF_DEL_FG))
                                            .child(res.stderr.trim().to_string()),
                                    )
                                }),
                        )
                    }),
            )
    }

    fn render_path_row(
        &self,
        label: &'static str,
        path: PathBuf,
        reveal_btn: Option<(&'static str, PathBuf)>,
        cx: &mut Context<Self>,
    ) -> impl IntoElement {
        let mono = mono_font_family();
        div()
            .flex()
            .flex_row()
            .items_center()
            .justify_between()
            .gap_3()
            .py_0p5()
            .font_family(mono)
            .text_size(px(11.5))
            .child(
                div()
                    .w(px(135.))
                    .flex_shrink_0()
                    .text_color(rgb(FG_SUBTLE))
                    .child(label),
            )
            .child(
                div()
                    .flex_1()
                    .truncate()
                    .text_color(rgb(FG_PRIMARY))
                    .child(path.display().to_string()),
            )
            .when_some(reveal_btn, |el, (btn_id, target)| {
                let id_str: SharedString = btn_id.into();
                el.child(
                    div()
                        .id(ElementId::Name(id_str))
                        .flex_shrink_0()
                        .px_2()
                        .py(px(2.))
                        .rounded_sm()
                        .cursor_pointer()
                        .bg(rgb(BG_CARD))
                        .border_1()
                        .border_color(rgb(BORDER_HAIRLINE))
                        .hover(|s| s.bg(rgb(BG_HOVER)))
                        .text_size(px(10.5))
                        .text_color(rgb(FG_PRIMARY))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.reveal_filesystem_path(target.clone(), cx);
                        }))
                        .child("Reveal"),
                )
            })
    }
}
