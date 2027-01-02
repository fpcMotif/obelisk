// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::OnceLock;

use obelisk_coffee::{bench, open_window, viewer::Viewer};
use obelisk_store::{ObeliskPaths, ObeliskReadStore, StorageEngine, resolve_default_obelisk_paths};

static CONFIG: OnceLock<RunConfig> = OnceLock::new();

const HELP: &str = "Obelisk Coffee
  --db PATH       Read this database instead of the default one
  --smoke-check   Open the database read-only, print its counts and exit
  --bench-ready   Print ready_at_ms once the first frame is drawn
  --bench N       Run N timed session-switch actions and exit

Cmd-1 sessions · Cmd-2 memories · Cmd-3 settings · Cmd-F search · Cmd-R refresh · Cmd-Q quit";

enum Mode {
    Normal,
    BenchReady,
    Bench(usize),
}

struct RunConfig {
    paths: ObeliskPaths,
    db: Option<PathBuf>,
    mode: Mode,
}

struct Args {
    db: Option<PathBuf>,
    smoke_check: bool,
    mode: Mode,
    help: bool,
}

fn parse(args: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut parsed = Args {
        db: None,
        smoke_check: false,
        mode: Mode::Normal,
        help: false,
    };
    let mut args = args;
    while let Some(arg) = args.next() {
        if let Some(path) = arg.strip_prefix("--db=") {
            if path.is_empty() {
                return Err("--db requires a non-empty path argument".into());
            }
            parsed.db = Some(PathBuf::from(path));
            continue;
        }
        if let Some(raw_n) = arg.strip_prefix("--bench=") {
            let actions = raw_n
                .parse::<usize>()
                .map_err(|_| format!("--bench requires a non-negative integer, got `{raw_n}`"))?;
            parsed.mode = Mode::Bench(actions);
            continue;
        }
        match arg.as_str() {
            "--smoke-check" => parsed.smoke_check = true,
            "--bench-ready" => parsed.mode = Mode::BenchReady,
            "--bench" => {
                let raw_n = args
                    .next()
                    .ok_or("--bench requires a numeric action count argument")?;
                let actions = raw_n.parse::<usize>().map_err(|_| {
                    format!("--bench requires a non-negative integer, got `{raw_n}`")
                })?;
                parsed.mode = Mode::Bench(actions);
            }
            "--help" | "-h" => parsed.help = true,
            "--db" => {
                let path = args.next().ok_or("--db requires a path argument")?;
                parsed.db = Some(PathBuf::from(path));
            }
            other => return Err(format!("Unknown option `{other}` (try --help)")),
        }
    }
    Ok(parsed)
}

fn smoke_check(db: &Path) -> Result<(), String> {
    if !db.exists() {
        println!("db={} exists=false", db.display());
        return Ok(());
    }
    let store = ObeliskReadStore::open_read_only(db).map_err(|e| e.to_string())?;
    let pragmas = store.pragma_diagnostics().map_err(|e| e.to_string())?;
    let stats = store.store_stats().map_err(|e| e.to_string())?;
    if !pragmas.read_only {
        return Err("the database did not open read-only".into());
    }
    println!(
        "db={} read_only=true journal={} sessions={} titled={} quiet={}",
        db.display(),
        pragmas.journal_mode,
        stats.total_sessions,
        stats.titled_sessions,
        stats.quiet_sessions
    );
    Ok(())
}

fn prepare() -> Result<(), String> {
    let args = parse(std::env::args().skip(1))?;
    if args.help {
        println!("{HELP}");
        std::process::exit(0);
    }
    let paths = resolve_default_obelisk_paths().map_err(|e| e.to_string())?;
    let db_check = args.db.as_ref().unwrap_or(&paths.db_path);
    if args.smoke_check {
        smoke_check(db_check)?;
        std::process::exit(0);
    }
    let _ = CONFIG.set(RunConfig {
        paths,
        db: args.db,
        mode: args.mode,
    });
    Ok(())
}

coffee::app!(before: || {
    if let Err(error) = prepare() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}, |cx| {
    let config = CONFIG.get().expect("config initialized in prepare()");
    let viewer = Viewer::with_paths(config.paths.clone(), config.db.clone());
    let (root, window) = open_window(cx, viewer);
    match config.mode {
        Mode::Normal => {}
        Mode::BenchReady => {
            cx.spawn_app(|| (), move |(), cx| {
                bench::print(bench::ready(cx, window));
            });
        }
        Mode::Bench(actions) => {
            cx.spawn_app(|| (), move |(), cx| {
                bench::start(
                    cx,
                    window,
                    root,
                    bench::Bench {
                        actions,
                        out: Rc::new(bench::print),
                        done: Rc::new(|| std::process::exit(0)),
                    },
                );
            });
        }
    }
});
