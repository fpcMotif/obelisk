use std::path::PathBuf;
use std::sync::OnceLock;

use obelisk_coffee::{open, viewer::Viewer};
use obelisk_store::{ObeliskReadStore, StorageEngine, resolve_default_obelisk_paths};

static DB: OnceLock<PathBuf> = OnceLock::new();

const HELP: &str = "Obelisk Coffee
  --db PATH       Read this database instead of the default one
  --smoke-check   Open the database read-only, print its counts and exit

Cmd-1 sessions · Cmd-2 memories · Cmd-3 settings · Cmd-F search · Cmd-R refresh · Cmd-Q quit";

struct Args {
    db: Option<PathBuf>,
    smoke_check: bool,
    help: bool,
}

fn parse(args: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut parsed = Args {
        db: None,
        smoke_check: false,
        help: false,
    };
    let mut args = args;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--smoke-check" => parsed.smoke_check = true,
            "--help" | "-h" => parsed.help = true,
            "--db" => {
                let path = args.next().ok_or("--db requires a path argument")?;
                parsed.db = Some(path.into());
            }
            other => return Err(format!("Unknown option `{other}` (try --help)")),
        }
    }
    Ok(parsed)
}

fn smoke_check(db: &PathBuf) -> Result<(), String> {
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
    let db = match args.db {
        Some(db) => db,
        None => {
            resolve_default_obelisk_paths()
                .map_err(|e| e.to_string())?
                .db_path
        }
    };
    if args.smoke_check {
        smoke_check(&db)?;
        std::process::exit(0);
    }
    DB.get_or_init(|| db);
    Ok(())
}

coffee::app!(before: || {
    if let Err(error) = prepare() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}, |cx| {
    let db = DB.get().cloned().unwrap_or_default();
    open(cx, Viewer::new(db));
});
