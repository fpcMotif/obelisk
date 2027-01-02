pub mod theme;
mod view;
pub mod viewer;

use coffee::{Cx, Entity, Window};

use crate::viewer::Viewer;

pub fn open(cx: &mut Cx, mut viewer: Viewer) -> Entity<Viewer> {
    viewer.refresh();
    let root = cx.new(viewer);
    cx.window(
        Window::new("Obelisk Coffee")
            .size(1280, 820)
            .min_size(900, 560)
            .transparent_titlebar()
            .traffic_lights(14, 15),
        root,
    );
    root.update(cx, |viewer, cx| viewer.watch(cx));
    root
}
