use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use coffee::{Cx, Driver, Entity};
use obelisk_coffee::{
    open,
    viewer::{MAX_PAGES, PAGE, Viewer},
};
use rusqlite::{Connection, params};

const SCHEMA: &str = include_str!("../../../packages/core/src/schema.sql");
const TITLED: usize = 1_200;

type Case = fn(&mut Ui);

const CASES: [(&str, Case); 9] = [
    ("tabs", tabs_switch_by_click_and_key),
    ("catalogue", catalogue_builds_only_visible_rows),
    ("catalogue-pages", catalogue_keeps_a_bounded_number_of_pages),
    ("search", search_filters_sessions),
    ("search-keys", command_f_focuses_search_and_escape_clears_it),
    ("quiet", quiet_toggle_switches_lists),
    ("session-open", clicking_a_session_shows_its_messages),
    ("empty-database", a_missing_database_is_explained),
    ("live-refresh", a_write_refreshes_the_list),
];

const TODO: [&str; 28] = [
    "source-filter",
    "project-filter",
    "message-matches",
    "jump-to-message",
    "timeline-heights",
    "timeline-anchor",
    "markdown",
    "message-meta",
    "session-header",
    "thinking",
    "meta-card",
    "skill-card",
    "workflow",
    "tool-call",
    "tool-diff",
    "tool-terminal",
    "tool-codeact",
    "tool-file",
    "tool-structured",
    "tool-long-output",
    "subagent",
    "memories-list",
    "memories-detail",
    "settings-storage",
    "settings-pragmas",
    "settings-spotlight",
    "settings-build",
    "legacy-warning",
];

struct Ui<'a> {
    driver: Driver<'a>,
    viewer: Entity<Viewer>,
    db: PathBuf,
}

impl Ui<'_> {
    fn click(&mut self, key: &str) {
        let at = self
            .driver
            .anchor(key)
            .unwrap_or_else(|| panic!("{key} is not shown"));
        self.driver.click(at.x + at.w / 2.0, at.y + at.h / 2.0);
        self.driver.settle();
    }

    fn press(&mut self, chord: &str) {
        let window = self.driver.window();
        self.driver.cx().activate_window(window);
        self.driver.key(chord);
        self.driver.settle();
    }

    fn tree(&mut self) -> String {
        self.driver.tree(None)
    }

    fn shown(&mut self, key: &str) -> bool {
        self.tree().contains(&format!("#{key} "))
    }

    fn says(&mut self, text: &str) -> bool {
        self.tree().contains(text)
    }

    fn read<T: 'static>(&mut self, f: impl FnOnce(&mut Viewer) -> T + 'static) -> T {
        self.viewer.update(self.driver.cx(), |viewer, _| f(viewer))
    }

    fn shot(&mut self, name: &str) {
        if let Ok(dir) = std::env::var("PARITY_SHOTS") {
            std::fs::create_dir_all(&dir).expect("create the screenshot folder");
            self.driver.shot(&format!("{dir}/{name}.png"));
        }
    }
}

fn seed(db: &Path) {
    let mut conn = Connection::open(db).expect("open the seed database");
    conn.query_row("PRAGMA journal_mode = WAL;", [], |_| Ok(()))
        .expect("enable WAL");
    conn.execute_batch(SCHEMA).expect("apply the schema");
    let tx = conn.transaction().expect("start seeding");
    for i in 0..TITLED + 3 {
        let title = (i < TITLED).then(|| format!("Session {i:04}"));
        let started = format!(
            "2026-06-{:02}T{:02}:{:02}:00Z",
            1 + i / 1440,
            i / 60 % 24,
            i % 60
        );
        tx.execute(
            "INSERT INTO sessions (id, title, project, started_at, git_branch, message_count, source)
             VALUES (?1, ?2, 'obelisk', ?3, 'main', 2, 'claude')",
            params![format!("s{i}"), title, started],
        )
        .expect("seed a session");
    }
    for (uuid, role, text) in [
        ("m1", "user", "Does the reader lock the database?"),
        (
            "m2",
            "assistant",
            "No. It opens the WAL database read-only.",
        ),
    ] {
        tx.execute(
            "INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, visibility, source)
             VALUES (?1, 's1199', ?2, ?2, '2026-06-01T19:59:00Z', ?3, 'text', 'visible', 'claude')",
            params![uuid, role, text],
        )
        .expect("seed a message");
    }
    tx.commit().expect("finish seeding");
}

fn tabs_switch_by_click_and_key(ui: &mut Ui) {
    assert!(ui.shown("sessions"));
    ui.click("tab-memories");
    assert!(!ui.shown("sessions"));
    ui.press("cmd-3");
    assert!(ui.shown("settings"));
    ui.press("cmd-1");
    assert!(ui.shown("sessions"));
}

fn catalogue_builds_only_visible_rows(ui: &mut Ui) {
    assert!(ui.says(&format!("{TITLED} shown")));
    assert!(ui.shown("session-s1199"), "the newest session comes first");
    assert!(!ui.shown("session-s0"));
    let built = ui.tree().matches("#session-s").count();
    assert!(built < 60, "{built} rows built for an 820 pt window");
    ui.shot("sessions");
}

fn catalogue_keeps_a_bounded_number_of_pages(ui: &mut Ui) {
    let held = ui.read(|viewer| {
        for row in (0..TITLED).step_by(PAGE) {
            viewer.show_rows(row, row + 20);
        }
        assert!(viewer.session(TITLED - 1).is_some(), "the last row loads");
        viewer.held_rows()
    });
    assert!(held <= PAGE * MAX_PAGES, "{held} rows held in memory");
}

fn search_filters_sessions(ui: &mut Ui) {
    ui.driver.type_into("sessions-search", "Session 0042");
    ui.driver.settle();
    assert!(ui.shown("session-s42"));
    assert!(ui.says("\"1 shown\""));
    ui.driver.type_into("sessions-search", "no such session");
    ui.driver.settle();
    assert!(ui.shown("no-sessions"));
}

fn command_f_focuses_search_and_escape_clears_it(ui: &mut Ui) {
    ui.press("cmd-2");
    ui.press("cmd-f");
    assert!(ui.driver.is_focused("sessions-search"));
    ui.driver.type_text("0042");
    ui.driver.settle();
    assert!(ui.says("\"1 shown\""));
    ui.press("escape");
    assert!(ui.says(&format!("{TITLED} shown")));
}

fn quiet_toggle_switches_lists(ui: &mut Ui) {
    ui.click("quiet-sessions");
    assert!(ui.says("\"3 shown\""));
    assert!(ui.says("Untitled session"));
    ui.click("normal-sessions");
    assert!(ui.says(&format!("{TITLED} shown")));
}

fn clicking_a_session_shows_its_messages(ui: &mut Ui) {
    assert!(ui.shown("no-selection"));
    ui.click("session-s1199");
    assert!(ui.shown("session-detail"));
    assert!(ui.says("Does the reader lock the database?"));
    assert!(ui.says("It opens the WAL database read-only."));
    ui.shot("session-open");
    ui.press("escape");
    assert!(ui.shown("no-selection"));
}

fn a_missing_database_is_explained(ui: &mut Ui) {
    let missing = ui.db.with_file_name("missing.sqlite");
    ui.read(move |viewer| {
        viewer.db_path = missing;
        viewer.refresh();
    });
    ui.driver.settle();
    assert!(ui.shown("no-database"));
    assert!(!ui.db.with_file_name("missing.sqlite").exists());
}

fn a_write_refreshes_the_list(ui: &mut Ui) {
    let deadline = Instant::now() + Duration::from_secs(20);
    let mut written = 0;
    while ui.read(|viewer| viewer.refreshes) == 0 {
        assert!(Instant::now() < deadline, "no refresh within 20 s");
        let conn = Connection::open(&ui.db).expect("open the database to write");
        conn.execute(
            "INSERT INTO sessions (id, title, project, started_at, source)
             VALUES (?1, 'Fresh session', 'obelisk', '2026-07-01T00:00:00Z', 'claude')",
            params![format!("fresh-{written}")],
        )
        .expect("write a session");
        drop(conn);
        written += 1;
        std::thread::sleep(Duration::from_millis(400));
        ui.driver.settle();
    }
    assert!(ui.says("Fresh session"));
}

fn check_list() {
    let cases: BTreeSet<&str> = CASES.iter().map(|(id, _)| *id).collect();
    assert_eq!(cases.len(), CASES.len(), "every case needs its own id");
    for id in TODO {
        assert!(!cases.contains(id), "{id} has a case; remove it from TODO");
    }
    println!("parity {} of {}", CASES.len(), CASES.len() + TODO.len());
    if std::env::var_os("PARITY_STRICT").is_some() {
        assert!(TODO.is_empty(), "still to port: {TODO:?}");
    }
}

fn check(cx: &mut Cx, id: &str, case: Case) {
    let dir = tempfile::tempdir().expect("create a temporary folder");
    let db = dir.path().join("obelisk.sqlite");
    seed(&db);
    let viewer = open(cx, Viewer::new(db.clone()));
    let window = *cx.windows().last().expect("the test window is open");
    let mut ui = Ui {
        driver: cx.driver(window),
        viewer,
        db,
    };
    ui.driver.settle();
    case(&mut ui);
    println!("ok {id}");
    drop(ui);
    cx.close_window(window);
}

fn main() {
    check_list();
    coffee::run_test(
        |cx| cx.stay_open_without_windows(),
        |cx| {
            for (id, case) in CASES {
                check(cx, id, case);
            }
        },
    )
}
