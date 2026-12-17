// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::fs;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use obelisk_rune::{
    ActiveTab, ObeliskApp, build_app_from_process,
    store::{CatalogueQuery, MemoryScope, ObeliskPaths, ProcessBuildRunner},
    worker::WorkerEngine,
};

fn run_bench_startup() {
    let t0 = Instant::now();
    let mut rt =
        build_app_from_process().headless_runtime((1280.0, 820.0), rune::Env::new(true, 1.0));
    rt.frame(0.0);
    let frame1_us = t0.elapsed().as_micros();

    let t_sql = Instant::now();
    let session_count = if let Ok(paths) = ObeliskPaths::resolve_from_process() {
        let mut engine = WorkerEngine::new(paths);
        let hydrated = engine.hydrate(
            &CatalogueQuery::default(),
            None,
            MemoryScope::Active,
            None,
            None,
        );
        hydrated.catalogue.total_session_count
    } else {
        0
    };
    let hydrate_us = t_sql.elapsed().as_micros();

    let _ =
        Arc::new(ProcessBuildRunner::default()) as Arc<dyn obelisk_rune::store::BuildCommandRunner>;
    let _ = std::mem::size_of::<ObeliskApp>();

    println!(
        "{{\"ok\":true,\"frame1_us\":{frame1_us},\"hydrate_us\":{hydrate_us},\"total_sessions\":{session_count}}}"
    );
}

#[derive(Default)]
struct HeadlessCliOpts {
    dark: bool,
    scale: f32,
    tab: Option<ActiveTab>,
    select_session: Option<String>,
    expand_tools: bool,
    tree_out: Option<String>,
    snap_out: Option<String>,
}

fn prepare_headless_runtime(opts: &HeadlessCliOpts) -> rune::Runtime<ObeliskApp> {
    let mut rt = build_app_from_process()
        .headless_runtime_with_on_ready((1280.0, 820.0), rune::Env::new(opts.dark, opts.scale));
    rt.frame(0.0);
    let settle = |rt: &mut rune::Runtime<ObeliskApp>| {
        for _ in 0..120 {
            rt.frame(1.0 / 60.0);
            if !rt.state.has_pending_work() {
                rt.settle_all();
                rt.frame(1.0 / 60.0);
                break;
            }
            std::thread::sleep(Duration::from_millis(4));
        }
    };
    settle(&mut rt);

    if let Some(session_id) = opts.select_session.clone() {
        rt.update(move |s, tx| {
            s.select_session(&session_id, tx);
            tx.instant();
        });
        settle(&mut rt);
    }

    if opts.expand_tools {
        let tool_triggers: Vec<String> = rt
            .elements()
            .into_iter()
            .filter_map(|e| e.key)
            .filter(|k| k.starts_with("tool-") && k.ends_with("-trigger"))
            .take(3)
            .collect();
        for key in tool_triggers {
            let _ = rt.try_click(&key);
        }
        settle(&mut rt);
    }

    if let Some(tab) = opts.tab {
        rt.update(move |s, tx| {
            s.set_active_tab(tab, tx);
            tx.instant();
        });
        settle(&mut rt);
    }

    rt
}

fn run_headless_capture(opts: &HeadlessCliOpts) -> Result<(), String> {
    let mut rt = prepare_headless_runtime(opts);

    if let Some(out_path) = &opts.tree_out {
        let a11y_str = rt.accessibility_json().to_string();
        let a11y_val: serde_json::Value =
            serde_json::from_str(&a11y_str).unwrap_or(serde_json::Value::Null);
        let warnings: Vec<String> = rt
            .overflow_warnings()
            .into_iter()
            .map(|w| w.message)
            .collect();
        let payload = serde_json::json!({
            "dark": opts.dark,
            "scale": opts.scale,
            "element_count": rt.elements().len(),
            "overflow_warnings": warnings,
            "accessibility": a11y_val,
        });
        let pretty = serde_json::to_string_pretty(&payload).map_err(|e| e.to_string())?;
        if out_path == "-" {
            println!("{pretty}");
        } else {
            fs::write(out_path, format!("{pretty}\n")).map_err(|e| e.to_string())?;
        }
    }

    if let Some(snap_path) = &opts.snap_out {
        let mut painter = rune::render::cpu_boot::CpuPainter::new(2);
        let pixels = painter.capture_subtree(&mut rt, "obelisk-root")?;
        let (width, height) = pixels.size();
        let rgba = pixels.rgba();
        rune::render::write_png(Path::new(snap_path), width, height, &rgba)
            .map_err(|e| e.to_string())?;
    }

    Ok(())
}

fn main() {
    let raw_args: Vec<String> = std::env::args().skip(1).collect();
    let mut opts = HeadlessCliOpts {
        dark: true,
        scale: 2.0,
        ..HeadlessCliOpts::default()
    };
    let mut idx = 0;
    while idx < raw_args.len() {
        match raw_args[idx].as_str() {
            "--version" | "-V" => {
                println!("obelisk-rune {}", env!("CARGO_PKG_VERSION"));
                return;
            }
            "--bench-startup" => {
                run_bench_startup();
                return;
            }
            "--scene" => {
                if let Some(scene) = raw_args.get(idx + 1) {
                    if scene == "light" {
                        opts.dark = false;
                    } else if scene == "dark" {
                        opts.dark = true;
                    }
                    idx += 2;
                    continue;
                }
            }
            "--scale" => {
                if let Some(val) = raw_args.get(idx + 1).and_then(|s| s.parse::<f32>().ok()) {
                    opts.scale = val.clamp(1.0, 3.0);
                    idx += 2;
                    continue;
                }
            }
            "--tab" => {
                if let Some(tab_name) = raw_args.get(idx + 1) {
                    opts.tab = match tab_name.as_str() {
                        "sessions" => Some(ActiveTab::Sessions),
                        "memories" => Some(ActiveTab::Memories),
                        "settings" => Some(ActiveTab::Settings),
                        _ => None,
                    };
                    idx += 2;
                    continue;
                }
            }
            "--select-session" => {
                if let Some(sid) = raw_args.get(idx + 1) {
                    opts.select_session = Some(sid.clone());
                    idx += 2;
                    continue;
                }
            }
            "--expand-tools" => {
                opts.expand_tools = true;
                idx += 1;
                continue;
            }
            "--tree" => {
                let target = raw_args
                    .get(idx + 1)
                    .cloned()
                    .unwrap_or_else(|| "-".to_owned());
                opts.tree_out = Some(target);
                idx += 2;
                continue;
            }
            "--snap" => {
                if let Some(target) = raw_args.get(idx + 1).cloned() {
                    opts.snap_out = Some(target);
                    idx += 2;
                    continue;
                }
            }
            _ => {}
        }
        idx += 1;
    }

    if opts.tree_out.is_some() || opts.snap_out.is_some() {
        if let Err(err) = run_headless_capture(&opts) {
            eprintln!("error running headless capture: {err}");
            std::process::exit(1);
        }
        return;
    }

    #[cfg(target_os = "macos")]
    if !rune::is_headless() {
        rune::prewarm_gpu();
    }

    rune::set_app_id("dev.obelisk.desktop");
    build_app_from_process().run();
}
