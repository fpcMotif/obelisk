// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use coffee::{Cx, Driver, Entity, Rect, pt};
use obelisk_coffee::{
    open,
    viewer::{MAX_PAGES, PAGE, Viewer},
};
use rusqlite::{Connection, params};

const SCHEMA: &str = include_str!("../../../packages/core/src/schema.sql");
const TITLED: usize = 1_200;

struct ParityCase {
    id: &'static str,
    seed: fn(&Path),
    run: fn(&mut Ui),
}

const CASES: [ParityCase; 37] = [
    ParityCase {
        id: "tabs",
        seed,
        run: tabs_switch_by_click_and_key,
    },
    ParityCase {
        id: "catalogue",
        seed,
        run: catalogue_builds_only_visible_rows,
    },
    ParityCase {
        id: "catalogue-pages",
        seed,
        run: catalogue_keeps_a_bounded_number_of_pages,
    },
    ParityCase {
        id: "search",
        seed,
        run: search_filters_sessions,
    },
    ParityCase {
        id: "search-keys",
        seed,
        run: command_f_focuses_search_and_escape_clears_it,
    },
    ParityCase {
        id: "quiet",
        seed,
        run: quiet_toggle_switches_lists,
    },
    ParityCase {
        id: "session-open",
        seed,
        run: clicking_a_session_shows_its_messages,
    },
    ParityCase {
        id: "empty-database",
        seed,
        run: a_missing_database_is_explained,
    },
    ParityCase {
        id: "live-refresh",
        seed,
        run: a_write_refreshes_the_list,
    },
    ParityCase {
        id: "source-filter",
        seed: seed_source_filter,
        run: source_filter_narrows_and_restores,
    },
    ParityCase {
        id: "project-filter",
        seed: seed_project_filter,
        run: project_filter_narrows_and_restores,
    },
    ParityCase {
        id: "message-matches",
        seed: seed_message_matches,
        run: message_matches_panel_expands_and_collapses,
    },
    ParityCase {
        id: "jump-to-message",
        seed: seed_jump_to_message,
        run: jump_to_message_opens_and_scrolls_to_hit,
    },
    ParityCase {
        id: "timeline-heights",
        seed: seed_timeline_heights,
        run: timeline_virtualizes_variable_heights,
    },
    ParityCase {
        id: "timeline-anchor",
        seed: seed_timeline_anchor,
        run: timeline_preserves_anchor_when_messages_prepend,
    },
    ParityCase {
        id: "markdown",
        seed: seed_markdown,
        run: markdown_renders_blocks_and_inline_code,
    },
    ParityCase {
        id: "message-meta",
        seed: seed_message_meta,
        run: message_meta_shows_role_model_tokens_and_time,
    },
    ParityCase {
        id: "session-header",
        seed: seed_session_header,
        run: session_header_shows_branch_tokens_and_summaries,
    },
    ParityCase {
        id: "thinking",
        seed: seed_thinking,
        run: thinking_toggles_reasoning_trace,
    },
    ParityCase {
        id: "meta-card",
        seed: seed_meta_card,
        run: meta_card_toggles_system_body,
    },
    ParityCase {
        id: "skill-card",
        seed: seed_skill_card,
        run: skill_card_toggles_skill_markdown,
    },
    ParityCase {
        id: "workflow",
        seed: seed_workflow,
        run: workflow_renders_phases_agents_and_siblings,
    },
    ParityCase {
        id: "tool-call",
        seed: seed_tool_call,
        run: tool_call_shows_error_badge_and_toggles_body,
    },
    ParityCase {
        id: "tool-diff",
        seed: seed_tool_diff,
        run: tool_diff_shows_counts_and_changed_lines,
    },
    ParityCase {
        id: "tool-terminal",
        seed: seed_tool_terminal,
        run: tool_terminal_shows_command_and_output,
    },
    ParityCase {
        id: "tool-codeact",
        seed: seed_tool_codeact,
        run: tool_codeact_shows_source_and_result,
    },
    ParityCase {
        id: "tool-file",
        seed: seed_tool_file,
        run: tool_file_shows_path_and_numbered_lines,
    },
    ParityCase {
        id: "tool-structured",
        seed: seed_tool_structured,
        run: tool_structured_shows_args_and_output,
    },
    ParityCase {
        id: "tool-long-output",
        seed: seed_tool_long_output,
        run: tool_long_output_expands_and_collapses,
    },
    ParityCase {
        id: "subagent",
        seed: seed_subagent,
        run: subagent_drills_in_and_pops_with_button_and_escape,
    },
    ParityCase {
        id: "memories-list",
        seed: seed_memories_list,
        run: memories_list_filters_by_search_project_and_archive,
    },
    ParityCase {
        id: "memories-detail",
        seed: seed_memories_detail,
        run: memories_detail_shows_local_md_and_jumps_to_source,
    },
    ParityCase {
        id: "settings-storage",
        seed: seed_settings_sample,
        run: settings_storage_shows_paths_and_reveal_buttons,
    },
    ParityCase {
        id: "settings-pragmas",
        seed: seed_settings_sample,
        run: settings_pragmas_shows_wal_diagnostics_and_counts,
    },
    ParityCase {
        id: "settings-spotlight",
        seed: seed_settings_sample,
        run: settings_spotlight_creates_metadata_never_index,
    },
    ParityCase {
        id: "settings-build",
        seed: seed_settings_sample,
        run: settings_build_reports_result_and_empty_state_offers_build,
    },
    ParityCase {
        id: "legacy-warning",
        seed: seed_legacy_warning,
        run: legacy_warning_shows_across_all_tabs,
    },
];

const TODO: [&str; 0] = [];

struct Ui<'a> {
    driver: Driver<'a>,
    viewer: Entity<Viewer>,
    db: PathBuf,
    root: PathBuf,
}

impl Ui<'_> {
    fn click(&mut self, key: &str) {
        let at = self.anchor(key);
        self.driver.click(at.x + at.w / 2.0, at.y + at.h / 2.0);
        self.driver.settle();
    }

    fn anchor(&mut self, key: &str) -> Rect {
        self.driver
            .anchor(key)
            .unwrap_or_else(|| panic!("{key} is not shown"))
    }

    fn press(&mut self, chord: &str) {
        let window = self.driver.window();
        self.driver.cx().activate_window(window);
        self.driver.key(chord);
        self.driver.settle();
    }

    fn type_into(&mut self, key: &str, text: &str) {
        self.driver.type_into(key, text);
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

fn init_db(db: &Path) -> Connection {
    let conn = Connection::open(db).expect("open the seed database");
    conn.query_row("PRAGMA journal_mode = WAL;", [], |_| Ok(()))
        .expect("enable WAL");
    conn.execute_batch(SCHEMA).expect("apply the schema");
    conn
}

struct SessionSeed<'a> {
    id: &'a str,
    title: Option<&'a str>,
    project: &'a str,
    started_at: &'a str,
    ended_at: Option<&'a str>,
    git_branch: Option<&'a str>,
    message_count: i64,
    jsonl_path: Option<&'a str>,
    source: &'a str,
}

impl<'a> SessionSeed<'a> {
    fn new(id: &'a str, title: &'a str) -> Self {
        Self {
            id,
            title: Some(title),
            project: "obelisk",
            started_at: "2026-06-01T12:00:00Z",
            ended_at: None,
            git_branch: Some("main"),
            message_count: 1,
            jsonl_path: None,
            source: "claude",
        }
    }

    fn project(mut self, project: &'a str) -> Self {
        self.project = project;
        self
    }

    fn started(mut self, started_at: &'a str) -> Self {
        self.started_at = started_at;
        self
    }

    fn ended(mut self, ended_at: &'a str) -> Self {
        self.ended_at = Some(ended_at);
        self
    }

    fn branch(mut self, branch: &'a str) -> Self {
        self.git_branch = Some(branch);
        self
    }

    fn count(mut self, count: i64) -> Self {
        self.message_count = count;
        self
    }

    fn jsonl(mut self, path: &'a str) -> Self {
        self.jsonl_path = Some(path);
        self
    }

    fn source(mut self, source: &'a str) -> Self {
        self.source = source;
        self
    }

    fn insert(self, conn: &Connection) {
        conn.execute(
            "INSERT INTO sessions (id, title, project, started_at, ended_at, git_branch, message_count, jsonl_path, source)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                self.id,
                self.title,
                self.project,
                self.started_at,
                self.ended_at,
                self.git_branch,
                self.message_count,
                self.jsonl_path,
                self.source,
            ],
        )
        .expect("seed a session");
    }
}

struct MsgSeed<'a> {
    uuid: &'a str,
    session_id: &'a str,
    msg_type: &'a str,
    role: &'a str,
    parent_uuid: Option<&'a str>,
    timestamp: &'a str,
    text: &'a str,
    content_type: &'a str,
    is_meta: i64,
    agent_id: Option<&'a str>,
    model: Option<&'a str>,
    input_tokens: Option<i64>,
    output_tokens: Option<i64>,
    turn_duration_ms: Option<i64>,
    source: &'a str,
}

impl<'a> MsgSeed<'a> {
    fn user(uuid: &'a str, session_id: &'a str, timestamp: &'a str, text: &'a str) -> Self {
        Self {
            uuid,
            session_id,
            msg_type: "user",
            role: "user",
            parent_uuid: None,
            timestamp,
            text,
            content_type: "text",
            is_meta: 0,
            agent_id: None,
            model: None,
            input_tokens: None,
            output_tokens: None,
            turn_duration_ms: None,
            source: "claude",
        }
    }

    fn assistant(uuid: &'a str, session_id: &'a str, timestamp: &'a str, text: &'a str) -> Self {
        Self {
            msg_type: "assistant",
            role: "assistant",
            ..Self::user(uuid, session_id, timestamp, text)
        }
    }

    fn parent(mut self, parent_uuid: &'a str) -> Self {
        self.parent_uuid = Some(parent_uuid);
        self
    }

    fn content_type(mut self, content_type: &'a str) -> Self {
        self.content_type = content_type;
        self
    }

    fn meta(mut self) -> Self {
        self.is_meta = 1;
        self
    }

    fn agent(mut self, agent_id: &'a str) -> Self {
        self.agent_id = Some(agent_id);
        self
    }

    fn model(mut self, model: &'a str) -> Self {
        self.model = Some(model);
        self
    }

    fn tokens(mut self, input: i64, output: i64) -> Self {
        self.input_tokens = Some(input);
        self.output_tokens = Some(output);
        self
    }

    fn duration(mut self, ms: i64) -> Self {
        self.turn_duration_ms = Some(ms);
        self
    }

    fn insert(self, conn: &Connection) {
        conn.execute(
            "INSERT INTO messages (
                uuid, session_id, type, role, parent_uuid, timestamp, text, content_type,
                is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
                turn_duration_ms, source
             ) VALUES (
                ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8,
                ?9, 'visible', ?10, ?11, ?12, ?13, ?14,
                ?15, ?16
             )",
            params![
                self.uuid,
                self.session_id,
                self.msg_type,
                self.role,
                self.parent_uuid,
                self.timestamp,
                self.text,
                self.content_type,
                self.is_meta,
                self.model,
                i64::from(self.agent_id.is_some()),
                self.agent_id,
                self.input_tokens,
                self.output_tokens,
                self.turn_duration_ms,
                self.source,
            ],
        )
        .expect("seed a message");
    }
}

struct ToolCallSeed<'a> {
    id: &'a str,
    message_uuid: &'a str,
    session_id: &'a str,
    name: &'a str,
    presentation: &'a str,
    input_json: &'a str,
    file_path: Option<&'a str>,
}

impl<'a> ToolCallSeed<'a> {
    fn new(
        id: &'a str,
        message_uuid: &'a str,
        session_id: &'a str,
        name: &'a str,
        input_json: &'a str,
    ) -> Self {
        Self {
            id,
            message_uuid,
            session_id,
            name,
            presentation: "default",
            input_json,
            file_path: None,
        }
    }

    fn presentation(mut self, presentation: &'a str) -> Self {
        self.presentation = presentation;
        self
    }

    fn file_path(mut self, file_path: &'a str) -> Self {
        self.file_path = Some(file_path);
        self
    }

    fn insert(self, conn: &Connection) {
        conn.execute(
            "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                self.id,
                self.message_uuid,
                self.session_id,
                self.name,
                self.presentation,
                self.input_json,
                self.file_path,
            ],
        )
        .expect("seed a tool call");
    }
}

fn insert_tool_result(
    conn: &Connection,
    tool_use_id: &str,
    message_uuid: &str,
    session_id: &str,
    content: &str,
    file_path: Option<&str>,
    is_error: bool,
) {
    conn.execute(
        "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![
            tool_use_id,
            message_uuid,
            session_id,
            content,
            file_path,
            i64::from(is_error),
        ],
    )
    .expect("seed a tool result");
}

struct MemorySeed<'a> {
    id: &'a str,
    session_id: &'a str,
    project: &'a str,
    message_start: Option<&'a str>,
    path: Option<&'a str>,
    summary: &'a str,
    created_at: &'a str,
    deleted_at: Option<&'a str>,
    deleted_reason: Option<&'a str>,
}

impl<'a> MemorySeed<'a> {
    fn new(
        id: &'a str,
        session_id: &'a str,
        project: &'a str,
        summary: &'a str,
        created_at: &'a str,
    ) -> Self {
        Self {
            id,
            session_id,
            project,
            message_start: None,
            path: None,
            summary,
            created_at,
            deleted_at: None,
            deleted_reason: None,
        }
    }

    fn message_start(mut self, message_start: &'a str) -> Self {
        self.message_start = Some(message_start);
        self
    }

    fn path(mut self, path: &'a str) -> Self {
        self.path = Some(path);
        self
    }

    fn archived(mut self, deleted_at: &'a str, deleted_reason: &'a str) -> Self {
        self.deleted_at = Some(deleted_at);
        self.deleted_reason = Some(deleted_reason);
        self
    }

    fn insert(self, conn: &Connection) {
        conn.execute(
            "INSERT INTO memories (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
             VALUES (?1, ?2, ?3, ?4, NULL, ?5, NULL, ?6, ?7, ?8, ?9)",
            params![
                self.id,
                self.session_id,
                self.project,
                self.message_start,
                self.path,
                self.summary,
                self.created_at,
                self.deleted_at,
                self.deleted_reason,
            ],
        )
        .expect("seed a memory");
    }
}

fn seed(db: &Path) {
    let mut conn = init_db(db);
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

fn seed_source_filter(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-claude", "Claude Session")
        .source("claude")
        .started("2026-06-03T00:00:00Z")
        .insert(&conn);
    SessionSeed::new("s-codex", "Codex Session")
        .source("codex")
        .started("2026-06-02T00:00:00Z")
        .insert(&conn);
    SessionSeed::new("s-cursor", "Cursor Session")
        .source("cursor")
        .started("2026-06-01T00:00:00Z")
        .insert(&conn);
}

fn seed_project_filter(db: &Path) {
    let conn = init_db(db);
    // `list_projects` sorts by `last_active DESC, project ASC`.
    SessionSeed::new("s-obelisk", "Obelisk Session")
        .project("obelisk")
        .started("2026-06-03T00:00:00Z")
        .insert(&conn);
    SessionSeed::new("s-alpha", "Alpha Session")
        .project("alpha")
        .started("2026-06-02T00:00:00Z")
        .insert(&conn);
    SessionSeed::new("s-beta", "Beta Session")
        .project("beta")
        .started("2026-06-01T00:00:00Z")
        .insert(&conn);
}

fn seed_message_matches(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-fts", "WAL Investigation")
        .count(2)
        .insert(&conn);
    MsgSeed::user(
        "m1",
        "s-fts",
        "2026-06-01T12:00:00Z",
        "Inspect the cobaltneedle WAL lock path",
    )
    .insert(&conn);
    MsgSeed::assistant(
        "m2",
        "s-fts",
        "2026-06-01T12:00:05Z",
        "No write locks are held by the viewer.",
    )
    .insert(&conn);
}

fn seed_jump_to_message(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-jump", "Long Jump Session")
        .count(35)
        .insert(&conn);
    for i in 0..35 {
        let uuid = format!("m{i:02}");
        let ts = format!("2026-06-01T10:00:{i:02}Z");
        let text = if i == 28 {
            "Target row containing zephyrmarker token\nExtra line A\nExtra line B".to_owned()
        } else {
            format!("Conversation entry {i:02}\nSupporting detail line for height")
        };
        if i % 2 == 0 {
            MsgSeed::user(&uuid, "s-jump", &ts, &text).insert(&conn);
        } else {
            MsgSeed::assistant(&uuid, "s-jump", &ts, &text).insert(&conn);
        }
    }
}

fn seed_timeline_heights(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-heights", "Variable Heights Session")
        .count(80)
        .insert(&conn);
    let tall_body = (1..=20)
        .map(|n| format!("Paragraph {n:02} inside a tall markdown message."))
        .collect::<Vec<_>>()
        .join("\n\n");
    for i in 0..80 {
        let uuid = format!("m{i:02}");
        let ts = format!("2026-06-01T10:{:02}:{:02}Z", i / 60, i % 60);
        if i % 2 == 0 {
            MsgSeed::user(&uuid, "s-heights", &ts, &format!("Short line {i:02}")).insert(&conn);
        } else {
            MsgSeed::assistant(&uuid, "s-heights", &ts, &tall_body).insert(&conn);
        }
    }
}

fn seed_timeline_anchor(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-anchor", "Anchor Stability Session")
        .count(60)
        .insert(&conn);
    for i in 0..60 {
        let uuid = format!("m{i:02}");
        let ts = format!("2026-06-01T10:{i:02}:00Z");
        let text =
            format!("Anchor row {i:02}\nSecond line of row {i:02}\nThird line of row {i:02}");
        if i % 2 == 0 {
            MsgSeed::user(&uuid, "s-anchor", &ts, &text).insert(&conn);
        } else {
            MsgSeed::assistant(&uuid, "s-anchor", &ts, &text).insert(&conn);
        }
    }
}

fn seed_markdown(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-md", "Markdown Session").insert(&conn);
    let body = "\
# Alpha Heading

## Beta Sub

- bullet item

1. ordered item

Use `inline_fn()` here.

> quoted line

---

```rust
let x = 1;
```";
    MsgSeed::assistant("m1", "s-md", "2026-06-01T12:00:00Z", body).insert(&conn);
}

fn seed_message_meta(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-meta-info", "Metadata Session")
        .count(2)
        .insert(&conn);
    MsgSeed::user(
        "m1",
        "s-meta-info",
        "2026-06-01T12:34:00Z",
        "User prompt message",
    )
    .insert(&conn);
    MsgSeed::assistant(
        "m2",
        "s-meta-info",
        "2026-06-01T12:34:00Z",
        "Assistant reply message",
    )
    .model("claude-sonnet-4-5")
    .tokens(1200, 320)
    .duration(840)
    .insert(&conn);
}

fn seed_session_header(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-hdr", "Header Session")
        .branch("feat/coffee")
        .jsonl("/tmp/fake.jsonl")
        .count(2)
        .started("2026-06-01T12:00:00Z")
        .ended("2026-06-01T12:30:00Z")
        .insert(&conn);
    MsgSeed::user("m1", "s-hdr", "2026-06-01T12:00:00Z", "Start").insert(&conn);
    MsgSeed::assistant("m2", "s-hdr", "2026-06-01T12:05:00Z", "Finish")
        .tokens(1500, 500)
        .insert(&conn);
    conn.execute(
        "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
         VALUES ('sum-1', 's-hdr', '2026-06-01T12:15:00Z', 'compaction', 'Compacted summary body text', 'visible', 1500, 500)",
        [],
    )
    .expect("seed a summary");
}

fn seed_thinking(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-think", "Thinking Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-think", "2026-06-01T12:00:00Z", "Final answer text").insert(&conn);
    MsgSeed::assistant(
        "m1:think",
        "s-think",
        "2026-06-01T12:00:01Z",
        "First reasoning line\nHidden reasoning trace secret",
    )
    .parent("m1")
    .content_type("thinking")
    .insert(&conn);
}

fn seed_meta_card(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-meta", "Meta Card Session").insert(&conn);
    MsgSeed::user(
        "m1",
        "s-meta",
        "2026-06-01T12:00:00Z",
        "System metadata header line\nMETA_BODY_MARKER_BEYOND_PREVIEW",
    )
    .meta()
    .insert(&conn);
}

fn seed_skill_card(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-skill", "Skill Card Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-skill", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-skill",
        "m1",
        "s-skill",
        "Skill",
        r#"{"skill":"obelisk"}"#,
    )
    .presentation("skill")
    .insert(&conn);
    MsgSeed::user(
        "m2",
        "s-skill",
        "2026-06-01T12:00:01Z",
        "# Obelisk Skill\n\nSKILL_BODY_MARKER",
    )
    .content_type("skill_instructions")
    .meta()
    .insert(&conn);
}

fn seed_workflow(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-wf", "Workflow Session").insert(&conn);
    MsgSeed::assistant("m1", "s-wf", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    ToolCallSeed::new("tc-wf", "m1", "s-wf", "Workflow", "{}").insert(&conn);
    ToolCallSeed::new(
        "tc-sib",
        "m1",
        "s-wf",
        "Grep",
        r#"{"pattern":"sibling_marker"}"#,
    )
    .insert(&conn);
    conn.execute(
        "INSERT INTO workflows (run_id, session_id, parent_tool_use_id, agent_count, duration_ms, total_tokens, status, workflow_name)
         VALUES ('run-1', 's-wf', 'tc-wf', 2, 3200, 1800, 'completed', 'coffee-audit')",
        [],
    )
    .expect("seed a workflow");
    for (agent_id, phase, label) in [
        ("wa-1", "discover", "Scout Agent"),
        ("wa-2", "verify", "Checker Agent"),
    ] {
        conn.execute(
            "INSERT INTO workflow_agents (agent_id, run_id, session_id, phase, label, state, duration_ms, tokens)
             VALUES (?1, 'run-1', 's-wf', ?2, ?3, 'done', 1600, 900)",
            params![agent_id, phase, label],
        )
        .expect("seed a workflow agent");
    }
}

fn seed_tool_call(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-tool", "Tool Call Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-tool", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-tool", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new("tc-ok", "m1", "s-tool", "Glob", r#"{"pattern":"*.rs"}"#).insert(&conn);
    insert_tool_result(
        &conn,
        "tc-ok",
        "m2",
        "s-tool",
        "src/main.rs\nTOOL_OK_BODY",
        None,
        false,
    );
    ToolCallSeed::new("tc-err", "m1", "s-tool", "Glob", r#"{"pattern":"missing"}"#).insert(&conn);
    insert_tool_result(
        &conn,
        "tc-err",
        "m2",
        "s-tool",
        "boom failed\nTOOL_ERR_BODY",
        None,
        true,
    );
}

fn seed_tool_diff(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-diff", "Diff Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-diff", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-diff", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-diff",
        "m1",
        "s-diff",
        "Edit",
        r#"{"file_path":"src/demo.rs","old_string":"let a = 1;\nlet old_line = 2;","new_string":"let a = 1;\nlet new_line_a = 2;\nlet new_line_b = 3;"}"#,
    )
    .file_path("src/demo.rs")
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-diff",
        "m2",
        "s-diff",
        "Updated src/demo.rs",
        Some("src/demo.rs"),
        false,
    );
}

fn seed_tool_terminal(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-term", "Terminal Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-term", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-term", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-bash",
        "m1",
        "s-term",
        "Bash",
        r#"{"command":"echo hello_coffee","description":"Print greeting"}"#,
    )
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-bash",
        "m2",
        "s-term",
        "hello_coffee\nterminal_ok",
        None,
        false,
    );
}

fn seed_tool_codeact(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-codeact", "CodeAct Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-codeact", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-codeact", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-exec",
        "m1",
        "s-codeact",
        "exec",
        r#"{"code":"const x = 21 * 2;\nreturn x;"}"#,
    )
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-exec",
        "m2",
        "s-codeact",
        "Script completed with cell ID cell-7\nWall time 0.4s\nOutput:\n{\"answer\":42}",
        None,
        false,
    );
}

fn seed_tool_file(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-file", "File Read Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-file", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-file", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-read",
        "m1",
        "s-file",
        "Read",
        r#"{"file_path":"/repo/demo.rs"}"#,
    )
    .file_path("/repo/demo.rs")
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-read",
        "m2",
        "s-file",
        "fn main() {}\nprintln!(\"hi\");",
        Some("/repo/demo.rs"),
        false,
    );
}

fn seed_tool_structured(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-struct", "Structured Tool Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-struct", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-struct", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-grep",
        "m1",
        "s-struct",
        "Grep",
        r#"{"pattern":"Needle","path":"native/coffee"}"#,
    )
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-grep",
        "m2",
        "s-struct",
        "native/coffee/src/lib.rs:1:Needle",
        None,
        false,
    );
}

fn seed_tool_long_output(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-long", "Long Output Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-long", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-long", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-long",
        "m1",
        "s-long",
        "Bash",
        r#"{"command":"seq 1 40","description":"Emit forty lines"}"#,
    )
    .insert(&conn);
    let output = (1..=40)
        .map(|n| format!("line-{n:02}"))
        .collect::<Vec<_>>()
        .join("\n");
    insert_tool_result(&conn, "tc-long", "m2", "s-long", &output, None, false);
}

fn seed_subagent(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-sub", "Parent Session")
        .count(2)
        .insert(&conn);
    MsgSeed::assistant("m1", "s-sub", "2026-06-01T12:00:00Z", "")
        .content_type("tool_use")
        .insert(&conn);
    MsgSeed::user("m2", "s-sub", "2026-06-01T12:00:01Z", "")
        .content_type("tool_result")
        .insert(&conn);
    ToolCallSeed::new(
        "tc-sub",
        "m1",
        "s-sub",
        "Agent",
        r#"{"description":"Audit coffee view"}"#,
    )
    .insert(&conn);
    insert_tool_result(
        &conn,
        "tc-sub",
        "m2",
        "s-sub",
        "Subagent completed",
        None,
        false,
    );
    conn.execute(
        "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
         VALUES ('sub-1', 's-sub', 'tc-sub', 'reviewer', 'Audit coffee view', 1200, 450)",
        [],
    )
    .expect("seed a subagent");
    MsgSeed::assistant(
        "sm1",
        "s-sub",
        "2026-06-01T12:00:02Z",
        "Subagent finding payload",
    )
    .agent("sub-1")
    .insert(&conn);
}

fn seed_memories_list(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-mem-list", "Memories Host").insert(&conn);
    MemorySeed::new(
        "mem-a1",
        "s-mem-list",
        "obelisk",
        "Obelisk active note one",
        "2026-06-03T10:00:00Z",
    )
    .insert(&conn);
    MemorySeed::new(
        "mem-a2",
        "s-mem-list",
        "obelisk",
        "Obelisk active note two",
        "2026-06-02T10:00:00Z",
    )
    .insert(&conn);
    MemorySeed::new(
        "mem-a3",
        "s-mem-list",
        "alpha",
        "Alpha active note alpha-unique",
        "2026-06-01T10:00:00Z",
    )
    .insert(&conn);
    MemorySeed::new(
        "mem-arch",
        "s-mem-list",
        "obelisk",
        "Retired archived memory note",
        "2026-05-20T10:00:00Z",
    )
    .archived("2026-06-10T00:00:00Z", "superseded")
    .insert(&conn);
}

fn seed_memories_detail(db: &Path) {
    let conn = init_db(db);
    let md_path = db.parent().expect("db has parent").join("memory-note.md");
    std::fs::write(
        &md_path,
        "# Architecture Note\n\nDurable markdown body marker.\n",
    )
    .expect("write local memory markdown");
    SessionSeed::new("s-mem", "Source Memory Session")
        .count(2)
        .insert(&conn);
    MsgSeed::user("m1", "s-mem", "2026-06-01T10:00:00Z", "Initial question").insert(&conn);
    MsgSeed::assistant(
        "m2",
        "s-mem",
        "2026-06-01T10:00:05Z",
        "Source evidence message",
    )
    .insert(&conn);
    let md_str = md_path.to_str().expect("utf-8 temp path");
    MemorySeed::new(
        "mem-local",
        "s-mem",
        "obelisk",
        "Local file note",
        "2026-06-05T10:00:00Z",
    )
    .message_start("m2")
    .path(md_str)
    .insert(&conn);
}

fn seed_settings_sample(db: &Path) {
    let conn = init_db(db);
    SessionSeed::new("s-settings", "Settings Sample")
        .source("claude")
        .insert(&conn);
    MsgSeed::user("m1", "s-settings", "2026-06-01T10:00:00Z", "Sample message").insert(&conn);
    MemorySeed::new(
        "mem-s1",
        "s-settings",
        "obelisk",
        "Active settings memory",
        "2026-06-01T10:00:00Z",
    )
    .insert(&conn);
}

fn seed_legacy_warning(db: &Path) {
    seed_settings_sample(db);
    let legacy_dir = db.parent().expect("db has parent").join(".claude");
    std::fs::create_dir_all(&legacy_dir).expect("create legacy .claude dir");
    std::fs::write(legacy_dir.join("obelisk.sqlite"), b"legacy").expect("write legacy placeholder");
}

// --- Existing 9 parity cases (preserved unchanged) ---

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

// --- New 28 parity cases ---

fn source_filter_narrows_and_restores(ui: &mut Ui) {
    assert!(ui.says("\"3 shown\""));
    ui.click("src-pill-codex");
    assert!(ui.says("\"1 shown\""));
    assert!(ui.shown("session-s-codex"));
    assert!(!ui.shown("session-s-claude"));
    assert!(!ui.shown("session-s-cursor"));
    ui.shot("source-filter");
    ui.click("src-pill-all");
    assert!(ui.says("\"3 shown\""));
    assert!(ui.shown("session-s-claude"));
    assert!(ui.shown("session-s-cursor"));
}

fn project_filter_narrows_and_restores(ui: &mut Ui) {
    assert!(ui.says("\"3 shown\""));
    ui.click("proj-pill-1");
    assert!(ui.says("\"1 shown\""));
    assert!(ui.shown("session-s-alpha"));
    assert!(!ui.shown("session-s-obelisk"));
    assert!(!ui.shown("session-s-beta"));
    ui.shot("project-filter");
    ui.click("proj-pill-all");
    assert!(ui.says("\"3 shown\""));
    assert!(ui.shown("session-s-obelisk"));
    assert!(ui.shown("session-s-beta"));
}

fn message_matches_panel_expands_and_collapses(ui: &mut Ui) {
    ui.type_into("sessions-search", "cobaltneedle");
    assert!(ui.shown("fts-matches-header"));
    assert!(ui.shown("fts-matches-count"));
    assert!(ui.shown("fts-matches-body"));
    assert!(ui.says("cobaltneedle"));
    ui.shot("message-matches");
    ui.click("fts-matches-header");
    assert!(!ui.shown("fts-matches-body"));
    ui.click("fts-matches-header");
    assert!(ui.shown("fts-matches-body"));
}

fn jump_to_message_opens_and_scrolls_to_hit(ui: &mut Ui) {
    ui.type_into("sessions-search", "zephyrmarker");
    ui.click("fts-hit-0");
    assert!(ui.shown("session-detail"));
    assert!(ui.says("Matched Evidence"));
    assert!(ui.says("zephyrmarker"));
    let viewport = ui.anchor("timeline");
    let row = ui.anchor("item-message:m28");
    assert!(
        row.y + row.h > viewport.y && row.y < viewport.y + viewport.h,
        "target row {row:?} is outside timeline viewport {viewport:?}"
    );
    ui.shot("jump-to-message");
}

fn timeline_virtualizes_variable_heights(ui: &mut Ui) {
    ui.click("session-s-heights");
    let built = ui.tree().matches("#item-").count();
    assert!(built < 35, "{built} timeline rows built near viewport");
    let short_row = ui.anchor("item-message:m00");
    let tall_row = ui.anchor("item-message:m01");
    assert!(
        tall_row.h > short_row.h + 60.0,
        "expected tall row ({}) > short row ({}) + 60",
        tall_row.h,
        short_row.h
    );
    ui.shot("timeline-heights");
}

fn timeline_preserves_anchor_when_messages_prepend(ui: &mut Ui) {
    ui.click("session-s-anchor");
    let viewport = ui.anchor("timeline");
    let center = pt(viewport.x + viewport.w / 2.0, viewport.y + viewport.h / 2.0);
    // Negative delta.y scrolls down under Coffee's natural trackpad sign convention.
    ui.driver.scroll(center, pt(0.0, -900.0), false);
    ui.driver.settle();

    let mut chosen: Option<(String, Rect)> = None;
    let mid_y = viewport.y + viewport.h * 0.5;
    let mut best_dist = f32::INFINITY;
    for i in 5..60 {
        let key = format!("item-message:m{i:02}");
        if let Some(rect) = ui.driver.anchor(&key)
            && rect.y >= viewport.y
            && rect.y + rect.h <= viewport.y + viewport.h
        {
            let dist = (rect.y + rect.h * 0.5 - mid_y).abs();
            if dist < best_dist {
                best_dist = dist;
                chosen = Some((key, rect));
            }
        }
    }
    let (anchor_key, before) = chosen.expect("a scrolled middle row should be visible");
    let base_refreshes = ui.read(|v| v.refreshes);

    let insert_early = |db: &Path, start: usize, count: usize| {
        let mut conn = Connection::open(db).expect("open db to prepend messages");
        let tx = conn.transaction().expect("start prepend transaction");
        for offset in 0..count {
            let idx = start + offset;
            let uuid = format!("early-{idx:02}");
            let ts = format!("2026-05-01T00:00:{idx:02}Z");
            MsgSeed::user(&uuid, "s-anchor", &ts, &format!("Early message {idx:02}")).insert(&tx);
        }
        tx.commit().expect("commit prepended messages");
    };
    insert_early(&ui.db, 0, 3);

    let deadline = Instant::now() + Duration::from_secs(20);
    let mut nudged = false;
    while ui.read(|v| v.refreshes) == base_refreshes {
        assert!(Instant::now() < deadline, "no refresh within 20 s");
        std::thread::sleep(Duration::from_millis(400));
        ui.driver.settle();
        if !nudged && Instant::now() + Duration::from_secs(17) < deadline {
            nudged = true;
            let conn = Connection::open(&ui.db).expect("open db to nudge watcher");
            SessionSeed::new("s-nudge", "Nudge Session")
                .started("2025-01-01T00:00:00Z")
                .insert(&conn);
            drop(conn);
        }
    }
    ui.driver.settle();
    assert!(
        ui.read(|v| v.active_items().len()) >= 63,
        "expected prepended messages to be loaded"
    );
    let after = ui.anchor(&anchor_key);
    assert!(
        (after.y - before.y).abs() <= 2.0,
        "anchor {anchor_key} shifted from {} to {}",
        before.y,
        after.y
    );
    ui.shot("timeline-anchor");
}

fn markdown_renders_blocks_and_inline_code(ui: &mut Ui) {
    ui.click("session-s-md");
    for expected in [
        "Alpha Heading",
        "Beta Sub",
        "bullet item",
        "ordered item",
        "inline_fn()",
        "quoted line",
        "rust",
        "let x = 1;",
    ] {
        assert!(ui.says(expected), "missing markdown output: {expected}");
    }
    ui.shot("markdown");
}

fn message_meta_shows_role_model_tokens_and_time(ui: &mut Ui) {
    ui.click("session-s-meta-info");
    for expected in [
        "\"Prompt\"",
        "\"Assistant\"",
        "claude-sonnet-4-5",
        "1.2k tok in / 320 tok out",
        "840ms",
        "2026-06-01 12:34",
    ] {
        assert!(ui.says(expected), "missing message metadata: {expected}");
    }
    ui.shot("message-meta");
}

fn session_header_shows_branch_tokens_and_summaries(ui: &mut Ui) {
    ui.click("session-s-hdr");
    for expected in [
        "feat/coffee",
        "Reveal Transcript",
        "1.5k tok in / 500 tok out",
        "Compaction / Session Summaries (1)",
    ] {
        assert!(ui.says(expected), "missing header detail: {expected}");
    }
    assert!(!ui.says("Compacted summary body text"));
    ui.click("toggle-session-summaries");
    assert!(ui.says("Compacted summary body text"));
    ui.shot("session-header");
}

fn thinking_toggles_reasoning_trace(ui: &mut Ui) {
    ui.click("session-s-think");
    assert!(ui.says("Final answer text"));
    assert!(!ui.says("Hidden reasoning trace secret"));
    ui.click("toggle-msg-think:message:m1");
    assert!(ui.says("Hidden reasoning trace secret"));
    ui.shot("thinking");
    ui.click("toggle-msg-think:message:m1");
    assert!(!ui.says("Hidden reasoning trace secret"));
}

fn meta_card_toggles_system_body(ui: &mut Ui) {
    ui.click("session-s-meta");
    assert!(ui.says("\"System\""));
    assert!(!ui.says("META_BODY_MARKER_BEYOND_PREVIEW"));
    ui.click("toggle-meta:meta:m1");
    assert!(ui.says("META_BODY_MARKER_BEYOND_PREVIEW"));
    ui.shot("meta-card");
}

fn skill_card_toggles_skill_markdown(ui: &mut Ui) {
    ui.click("session-s-skill");
    assert!(ui.says("\"Skill\""));
    assert!(ui.says("View SKILL.md"));
    assert!(!ui.says("SKILL_BODY_MARKER"));
    ui.click("toggle-skill:skill:m1");
    assert!(ui.says("SKILL_BODY_MARKER"));
    assert!(ui.says("Hide SKILL.md"));
    ui.shot("skill-card");
}

fn workflow_renders_phases_agents_and_siblings(ui: &mut Ui) {
    ui.click("session-s-wf");
    for expected in [
        "\"Workflow\"",
        "coffee-audit",
        "completed",
        "Phase: discover",
        "Phase: verify",
        "Scout Agent",
        "Checker Agent",
        "Grep",
        "sibling_marker",
    ] {
        assert!(ui.says(expected), "missing workflow detail: {expected}");
    }
    ui.shot("workflow");
}

fn tool_call_shows_error_badge_and_toggles_body(ui: &mut Ui) {
    ui.click("session-s-tool");
    assert!(ui.says("Glob"));
    assert!(ui.says("*.rs"));
    assert!(ui.says("\"error\""));
    assert!(!ui.says("TOOL_OK_BODY"));
    assert!(!ui.says("TOOL_ERR_BODY"));
    ui.click("hdr-tool:message:m1:tc-ok:0");
    assert!(ui.says("TOOL_OK_BODY"));
    ui.click("hdr-tool:message:m1:tc-err:1");
    assert!(ui.says("TOOL_ERR_BODY"));
    ui.shot("tool-call");
}

fn tool_diff_shows_counts_and_changed_lines(ui: &mut Ui) {
    ui.click("session-s-diff");
    ui.click("hdr-tool:message:m1:tc-diff:0");
    for expected in [
        "+2",
        "-1",
        "let old_line = 2;",
        "let new_line_a = 2;",
        "let new_line_b = 3;",
    ] {
        assert!(ui.says(expected), "missing diff content: {expected}");
    }
    ui.shot("tool-diff");
}

fn tool_terminal_shows_command_and_output(ui: &mut Ui) {
    ui.click("session-s-term");
    ui.click("hdr-tool:message:m1:tc-bash:0");
    for expected in ["$ echo hello_coffee", "Print greeting", "terminal_ok"] {
        assert!(ui.says(expected), "missing terminal content: {expected}");
    }
    ui.shot("tool-terminal");
}

fn tool_codeact_shows_source_and_result(ui: &mut Ui) {
    ui.click("session-s-codeact");
    ui.click("hdr-tool:message:m1:tc-exec:0");
    for expected in ["CodeAct JS", "const x = 21 * 2;", "cell:cell-7", "42"] {
        assert!(ui.says(expected), "missing codeact content: {expected}");
    }
    ui.shot("tool-codeact");
}

fn tool_file_shows_path_and_numbered_lines(ui: &mut Ui) {
    ui.click("session-s-file");
    ui.click("hdr-tool:message:m1:tc-read:0");
    for expected in ["File contents", "/repo/demo.rs", "1 │", "fn main() {}"] {
        assert!(ui.says(expected), "missing file content: {expected}");
    }
    ui.shot("tool-file");
}

fn tool_structured_shows_args_and_output(ui: &mut Ui) {
    ui.click("session-s-struct");
    ui.click("hdr-tool:message:m1:tc-grep:0");
    for expected in [
        "pattern",
        "Needle",
        "native/coffee",
        "native/coffee/src/lib.rs:1:Needle",
    ] {
        assert!(ui.says(expected), "missing structured content: {expected}");
    }
    ui.shot("tool-structured");
}

fn tool_long_output_expands_and_collapses(ui: &mut Ui) {
    ui.click("session-s-long");
    ui.click("hdr-tool:message:m1:tc-long:0");
    assert!(ui.says("line-01"));
    assert!(!ui.says("line-40"));
    assert!(ui.says("Show all 40 lines"));
    ui.click("lines-btn-tool:message:m1:tc-long:0:all-lines");
    assert!(ui.says("line-40"));
    assert!(ui.says("Collapse output (40 lines)"));
    ui.shot("tool-long-output");
}

fn subagent_drills_in_and_pops_with_button_and_escape(ui: &mut Ui) {
    ui.click("session-s-sub");
    assert!(!ui.says("Subagent finding payload"));
    ui.click("sub-drill-tool:message:m1:tc-sub:0");
    assert!(ui.shown("subagent-banner"));
    assert!(ui.says("Subagent finding payload"));
    ui.shot("subagent");
    ui.click("subagent-back-btn");
    assert!(!ui.shown("subagent-banner"));
    assert!(ui.shown("session-detail"));

    ui.click("sub-drill-tool:message:m1:tc-sub:0");
    assert!(ui.shown("subagent-banner"));
    ui.press("escape");
    assert!(!ui.shown("subagent-banner"));
    assert!(ui.shown("session-detail"));
}

fn memories_list_filters_by_search_project_and_archive(ui: &mut Ui) {
    ui.click("tab-memories");
    assert!(ui.says("\"Active (3)\""));
    assert!(ui.says("\"Archived (1)\""));
    assert!(ui.says("\"3 shown\""));

    ui.type_into("memories-search", "alpha-unique");
    assert!(ui.says("\"1 shown\""));
    assert!(ui.shown("mem-row-mem-a3"));
    ui.press("escape");
    assert!(ui.says("\"3 shown\""));

    // Distinct active projects sorted alphabetically: alpha (0), obelisk (1).
    ui.click("mem-proj-0");
    assert!(ui.says("\"1 shown\""));
    assert!(ui.shown("mem-row-mem-a3"));
    ui.click("mem-proj-all");
    assert!(ui.says("\"3 shown\""));

    ui.click("mem-toggle-archived");
    assert!(ui.says("\"1 shown\""));
    assert!(ui.shown("mem-row-mem-arch"));
    ui.shot("memories-list");
}

fn memories_detail_shows_local_md_and_jumps_to_source(ui: &mut Ui) {
    ui.click("tab-memories");
    for expected in [
        "Local Markdown",
        "2026-06-05",
        "Durable markdown body marker.",
        "Reveal Markdown File",
    ] {
        assert!(ui.says(expected), "missing memory detail: {expected}");
    }
    let hash_present = ui.read(|v| {
        v.filtered_memories
            .first()
            .is_some_and(|m| !m.content_hash.is_empty())
    });
    assert!(hash_present, "expected non-empty memory content hash");
    ui.shot("memories-detail");
    ui.click("mem-open-source-session");
    assert!(ui.shown("sessions"));
    assert!(ui.shown("session-detail"));
    assert!(ui.says("Matched Evidence"));
    assert!(ui.says("Source evidence message"));
}

fn settings_storage_shows_paths_and_reveal_buttons(ui: &mut Ui) {
    ui.click("tab-settings");
    for expected in [
        "Storage Layout & Paths",
        "layout: custom",
        "\"db_path\"",
        "\"data_dir\"",
        "\"config_dir\"",
        "\"settings_path\"",
        "\"writer_lock_path\"",
    ] {
        assert!(ui.says(expected), "missing storage setting: {expected}");
    }
    for key in ["reveal-db-path", "reveal-data-dir", "reveal-settings-path"] {
        assert!(ui.shown(key), "missing reveal button: {key}");
    }
    ui.shot("settings-storage");
}

fn settings_pragmas_shows_wal_diagnostics_and_counts(ui: &mut Ui) {
    ui.click("tab-settings");
    for expected in [
        "Read-Only WAL Pragma & Index Diagnostics",
        "\"true\"",
        "\"wal\"",
        "\"db_bytes\"",
        "\"wal_bytes\"",
        "sessions (total / titled / quiet)",
        "memories (active / archived)",
        "\"claude\"",
    ] {
        assert!(ui.says(expected), "missing pragma diagnostic: {expected}");
    }
    ui.shot("settings-pragmas");
}

fn settings_spotlight_creates_metadata_never_index(ui: &mut Ui) {
    ui.click("tab-settings");
    assert!(ui.says("Missing — Spotlight may index WAL files"));
    let marker = ui.root.join(".metadata_never_index");
    assert!(!marker.exists());
    ui.click("create-metadata-never-index-btn");
    assert!(
        marker.exists(),
        "expected .metadata_never_index to be created"
    );
    assert!(ui.says("Active — Spotlight excluded"));
    ui.shot("settings-spotlight");
}

fn settings_build_reports_result_and_empty_state_offers_build(ui: &mut Ui) {
    ui.click("tab-settings");
    ui.click("settings-run-obelisk-build");
    let deadline = Instant::now() + Duration::from_secs(15);
    while ui.read(|v| v.build_in_progress) {
        assert!(
            Instant::now() < deadline,
            "build did not settle within 15 s"
        );
        std::thread::sleep(Duration::from_millis(100));
        ui.driver.settle();
    }
    ui.driver.settle();
    assert!(ui.shown("build-result-card"));
    ui.shot("settings-build");

    let missing = ui.root.join("missing.sqlite");
    ui.read(move |viewer| {
        viewer.db_path = missing;
        viewer.refresh();
    });
    ui.driver.settle();
    ui.click("tab-sessions");
    assert!(ui.shown("no-database"));
    assert!(ui.shown("empty-run-build-btn"));
}

fn legacy_warning_shows_across_all_tabs(ui: &mut Ui) {
    for tab_key in ["tab-sessions", "tab-memories", "tab-settings"] {
        ui.click(tab_key);
        assert!(
            ui.shown("legacy-warning"),
            "legacy-warning banner missing on {tab_key}"
        );
        assert!(
            ui.says("was not copied to the selected layout"),
            "legacy-warning copy missing on {tab_key}"
        );
    }
    ui.shot("legacy-warning");
}

fn check_list() {
    let cases: BTreeSet<&str> = CASES.iter().map(|c| c.id).collect();
    assert_eq!(cases.len(), CASES.len(), "every case needs its own id");
    for id in TODO {
        assert!(!cases.contains(id), "{id} has a case; remove it from TODO");
    }
    println!("parity {} of {}", CASES.len(), CASES.len() + TODO.len());
    if std::env::var_os("PARITY_STRICT").is_some() {
        assert!(TODO.is_empty(), "still to port: {TODO:?}");
    }
}

fn check(cx: &mut Cx, case: &ParityCase) {
    let dir = tempfile::tempdir().expect("create a temporary folder");
    let root = dir.path().to_path_buf();
    let db = root.join("obelisk.sqlite");
    (case.seed)(&db);
    let viewer = open(cx, Viewer::new(db.clone()));
    let window = *cx.windows().last().expect("the test window is open");
    let mut ui = Ui {
        driver: cx.driver(window),
        viewer,
        db,
        root,
    };
    ui.driver.settle();
    (case.run)(&mut ui);
    println!("ok {}", case.id);
    drop(ui);
    cx.close_window(window);
}

fn main() {
    check_list();
    coffee::run_test(
        |cx| cx.stay_open_without_windows(),
        |cx| {
            for case in &CASES {
                check(cx, case);
            }
        },
    )
}
