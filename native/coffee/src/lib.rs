// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

pub mod bench;
mod markdown;
mod memories_view;
mod sessions_view;
mod settings_view;
pub mod theme;
mod timeline_view;
mod ui;
mod view;
pub mod viewer;

use coffee::{Cx, Entity, Window, WindowId};

use crate::viewer::Viewer;

pub fn open_window(cx: &mut Cx, mut viewer: Viewer) -> (Entity<Viewer>, WindowId) {
    viewer.refresh();
    let root = cx.new(viewer);
    let window = cx.window(
        Window::new("Obelisk Coffee")
            .size(1280, 820)
            .min_size(900, 560)
            .transparent_titlebar()
            .traffic_lights(14, 15),
        root,
    );
    root.update(cx, |viewer, cx| viewer.watch(cx));
    (root, window)
}

pub fn open(cx: &mut Cx, viewer: Viewer) -> Entity<Viewer> {
    open_window(cx, viewer).0
}
