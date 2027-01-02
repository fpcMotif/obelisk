// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::io::Write;
use std::rc::Rc;
use std::time::{Duration, Instant};

use coffee::{Cx, Entity, WindowId, pt};

use crate::viewer::Viewer;

const BETWEEN: Duration = Duration::from_millis(20);

#[derive(Clone)]
pub struct Bench {
    pub actions: usize,
    pub out: Rc<dyn Fn(String)>,
    pub done: Rc<dyn Fn()>,
}

pub fn print(line: String) {
    println!("{line}");
    let _ = std::io::stdout().flush();
}

pub fn ready(cx: &mut Cx, window: WindowId) -> String {
    cx.draw_now(window);
    let epoch = std::time::UNIX_EPOCH
        .elapsed()
        .map_or(0, |since| since.as_millis());
    format!("ready_at_ms={epoch}")
}

pub fn start(cx: &mut Cx, window: WindowId, root: Entity<Viewer>, bench: Bench) {
    cx.draw_now(window);
    let frame = if cx.is_headless() {
        "headless"
    } else {
        "committed"
    };
    (bench.out)(format!("frame={frame}"));
    let candidates: Vec<String> = root.update(cx, |viewer, _| {
        (0..20)
            .filter_map(|i| viewer.session(i))
            .map(|session| format!("session-{}", session.id))
            .collect()
    });
    let list_bounds = cx.driver(window).anchor("sessions");
    let mut keys = Vec::new();
    for key in candidates {
        if keys.contains(&key) {
            continue;
        }
        let Some(rect) = cx.driver(window).anchor(&key) else {
            continue;
        };
        if rect.w <= 0.0 || rect.h <= 0.0 {
            continue;
        }
        let center = pt(rect.x + rect.w / 2.0, rect.y + rect.h / 2.0);
        if list_bounds.is_some_and(|bounds| !bounds.contains(center)) {
            continue;
        }
        keys.push(key);
    }
    if keys.len() < 2 {
        eprintln!(
            "expected at least 2 visible session rows to benchmark, found {}",
            keys.len()
        );
        std::process::exit(1);
    }
    next(cx, window, Rc::new(keys), bench, 0);
}

fn next(cx: &mut Cx, window: WindowId, keys: Rc<Vec<String>>, bench: Bench, at: usize) {
    if at == bench.actions {
        (bench.done)();
        return;
    }
    cx.spawn_app(
        || std::thread::sleep(BETWEEN),
        move |(), cx| {
            let key = keys[at % keys.len()].clone();
            let Some(row) = cx.driver(window).anchor(&key) else {
                eprintln!("the {key} row is not shown");
                std::process::exit(1);
            };
            let (x, y) = (row.x + row.w / 2.0, row.y + row.h / 2.0);
            let started = Instant::now();
            cx.driver(window).command(&format!("click {x} {y}"));
            cx.draw_now(window);
            (bench.out)(format!(
                "action_ms={:.3}",
                started.elapsed().as_secs_f64() * 1e3
            ));
            next(cx, window, keys, bench, at + 1);
        },
    );
}
