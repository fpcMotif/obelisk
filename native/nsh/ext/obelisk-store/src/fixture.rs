// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Deterministic WAL SQLite fixture builder, live-turn writer, and mock CLI
//! generator for headless NSH UI and Rust integration tests.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use rusqlite::{Connection, OptionalExtension, params};

/// Exact pinned Obelisk Core SQLite schema (`packages/core/src/schema.sql`).
pub const CORE_SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

static TEMP_HOME_COUNTER: AtomicU64 = AtomicU64::new(1);
static LIVE_TURN_COUNTER: AtomicU64 = AtomicU64::new(1);

/// Seeds `data_dir` with `obelisk.sqlite` initialized in WAL mode using Obelisk's
/// pinned `schema.sql`, multi-provider sessions, subagents, workflows, summaries,
/// durable memory files, and `index_state` markers. Returns the path to `obelisk.sqlite`.
pub fn seed_fixture_at(data_dir: &Path) -> Result<PathBuf, String> {
    fs::create_dir_all(data_dir)
        .map_err(|err| format!("Failed to create fixture directory {}: {err}", data_dir.display()))?;

    let memories_dir = data_dir.join("memories");
    fs::create_dir_all(&memories_dir).map_err(|err| {
        format!(
            "Failed to create fixture memories directory {}: {err}",
            memories_dir.display()
        )
    })?;

    let mem1_path = memories_dir.join("wal-tuning.md");
    fs::write(
        &mem1_path,
        "# WAL Read-Only Contract\n\nAlways set `busy_timeout = 250` and `cache_size = -16000`.",
    )
    .map_err(|err| format!("Failed to write {}: {err}", mem1_path.display()))?;

    let mem3_path = memories_dir.join("old-draft.md");
    fs::write(
        &mem3_path,
        "# Deprecated Draft\n\nEarlier pre-ADR-0007 notes superseded by canonical transcript records.\n",
    )
    .map_err(|err| format!("Failed to write {}: {err}", mem3_path.display()))?;

    let db_path = data_dir.join("obelisk.sqlite");
    let mut conn = Connection::open(&db_path)
        .map_err(|err| format!("Failed to open fixture SQLite database {}: {err}", db_path.display()))?;

    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA busy_timeout = 5000;",
    )
    .map_err(|err| format!("Failed to configure WAL pragmas on {}: {err}", db_path.display()))?;

    conn.execute_batch(CORE_SCHEMA_SQL)
        .map_err(|err| format!("Failed to initialize schema.sql on {}: {err}", db_path.display()))?;

    let tx = conn
        .transaction()
        .map_err(|err| format!("Failed to begin seed transaction: {err}"))?;

    seed_sessions(&tx)?;
    seed_session_one_records(&tx)?;
    seed_session_two_records(&tx)?;
    seed_session_three_records(&tx)?;
    seed_session_four_records(&tx)?;
    seed_memories(&tx, &mem1_path, &mem3_path)?;
    seed_index_state(&tx)?;

    tx.commit()
        .map_err(|err| format!("Failed to commit fixture seed transaction: {err}"))?;

    let _ = conn.execute_batch("PRAGMA wal_checkpoint(PASSIVE);");

    Ok(db_path)
}

/// Creates a uniquely named temporary `OBELISK_HOME` directory (using PID + atomic counter),
/// seeds it via [`seed_fixture_at`], and returns its canonical path string.
pub fn create_seeded_temp_home() -> Result<String, String> {
    let base_temp = std::env::temp_dir();
    let pid = std::process::id();

    let created_dir = loop {
        let seq = TEMP_HOME_COUNTER.fetch_add(1, Ordering::Relaxed);
        let candidate = base_temp.join(format!("obelisk-nsh-fixture-{pid}-{seq}"));
        match fs::create_dir(&candidate) {
            Ok(()) => break candidate,
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(err) => {
                return Err(format!(
                    "Failed to create seeded temp home {}: {err}",
                    candidate.display()
                ));
            }
        }
    };

    let canonical_dir = fs::canonicalize(&created_dir).map_err(|err| {
        format!(
            "Failed to canonicalize seeded temp home {}: {err}",
            created_dir.display()
        )
    })?;

    seed_fixture_at(&canonical_dir)?;

    Ok(canonical_dir.to_string_lossy().into_owned())
}

/// Opens `<home_dir>/obelisk.sqlite` in WAL write mode, inserts a visible assistant turn,
/// and increments `sessions.message_count` / advances `sessions.ended_at` for live WAL watcher tests.
pub fn append_live_turn(
    home_dir: &Path,
    session_id: &str,
    message_uuid: &str,
    text: &str,
) -> Result<(), String> {
    let db_path = home_dir.join("obelisk.sqlite");
    if !db_path.exists() {
        return Err(format!(
            "Fixture database does not exist at {}",
            db_path.display()
        ));
    }

    let mut conn = Connection::open(&db_path)
        .map_err(|err| format!("Failed to open {} for live turn: {err}", db_path.display()))?;

    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA busy_timeout = 5000;",
    )
    .map_err(|err| format!("Failed configuring WAL writer pragmas: {err}"))?;

    let seq = LIVE_TURN_COUNTER.fetch_add(1, Ordering::Relaxed);
    let minutes = (seq / 60_000) % 60;
    let seconds = (seq / 1_000) % 60;
    let millis = seq % 1_000;
    let timestamp = format!("2026-12-18T00:{minutes:02}:{seconds:02}.{millis:03}Z");

    let tx = conn
        .transaction()
        .map_err(|err| format!("Failed to start live-turn transaction: {err}"))?;

    let session_meta: Option<(Option<String>, Option<String>)> = tx
        .query_row(
            "SELECT source, project_path FROM sessions WHERE id = ?1",
            params![session_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()
        .map_err(|err| format!("Failed to inspect session {session_id}: {err}"))?;

    let (source, cwd) = match session_meta {
        Some((src, path)) => (src.unwrap_or_else(|| "claude".to_string()), path),
        None => ("claude".to_string(), None),
    };

    tx.execute(
        "INSERT OR REPLACE INTO messages (
            uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
            is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
            cwd, skill, turn_duration_ms, source, harness_kind
        ) VALUES (
            ?1, ?2, 'assistant', NULL, ?3, 'assistant', ?4, 'text',
            0, 'visible', 'claude-opus-4-6', 0, NULL, 240, 95,
            ?5, NULL, 610, ?6, NULL
        )",
        params![message_uuid, session_id, timestamp, text, cwd, source],
    )
    .map_err(|err| format!("Failed to insert live message {message_uuid}: {err}"))?;

    tx.execute(
        "UPDATE sessions
         SET message_count = COALESCE(message_count, 0) + 1,
             ended_at = ?2
         WHERE id = ?1",
        params![session_id, timestamp],
    )
    .map_err(|err| format!("Failed to update session {session_id} after live turn: {err}"))?;

    tx.commit()
        .map_err(|err| format!("Failed to commit live turn {message_uuid}: {err}"))?;

    Ok(())
}

/// Writes an executable POSIX shell script `<home_dir>/mock-obelisk` that handles `--build`
/// and prints a deterministic JSON result envelope with exit status 0.
pub fn write_mock_obelisk_cli(home_dir: &Path) -> Result<String, String> {
    fs::create_dir_all(home_dir).map_err(|err| {
        format!(
            "Failed to create directory {} for mock CLI: {err}",
            home_dir.display()
        )
    })?;

    let script_path = home_dir.join("mock-obelisk");
    let default_db = home_dir.join("obelisk.sqlite");
    let escaped_default_db = default_db
        .to_string_lossy()
        .replace('\\', "\\\\")
        .replace('"', "\\\"");

    let script = format!(
        "#!/bin/sh\n\
         set -eu\n\
         if [ \"${{1:-}}\" = \"--version\" ] || [ \"${{1:-}}\" = \"-v\" ]; then\n\
           printf '0.2.0-mock\\n'\n\
           exit 0\n\
         fi\n\
         if [ -n \"${{OBELISK_HOME:-}}\" ]; then\n\
           DB_OUT=\"${{OBELISK_HOME}}/obelisk.sqlite\"\n\
         else\n\
           DB_OUT=\"{escaped_default_db}\"\n\
         fi\n\
         printf '{{\"ok\":true,\"sessions\":4,\"messages\":15,\"db\":\"%s\",\"skipped\":false}}\\n' \"$DB_OUT\"\n\
         exit 0\n"
    );

    fs::write(&script_path, script)
        .map_err(|err| format!("Failed to write mock CLI {}: {err}", script_path.display()))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let perms = fs::Permissions::from_mode(0o755);
        fs::set_permissions(&script_path, perms).map_err(|err| {
            format!(
                "Failed to mark mock CLI executable at {}: {err}",
                script_path.display()
            )
        })?;
    }

    Ok(script_path.to_string_lossy().into_owned())
}

/// Removes a temporary fixture directory created by [`create_seeded_temp_home`].
pub fn cleanup_seeded_temp_home(home_dir: &Path) -> Result<(), String> {
    if home_dir.as_os_str().is_empty() || home_dir == Path::new("/") {
        return Err("Refusing to remove empty or root path".to_string());
    }
    if !home_dir.exists() {
        return Ok(());
    }
    fs::remove_dir_all(home_dir).map_err(|err| {
        format!(
            "Failed to clean up temporary fixture home {}: {err}",
            home_dir.display()
        )
    })
}

fn seed_sessions(conn: &Connection) -> Result<(), String> {
    let sessions = [
        (
            "claude:/workspace/obelisk:sess-001",
            "Optimize SQLite WAL reader and FTS5 search",
            "obelisk",
            "/workspace/obelisk",
            "2026-12-15T09:50:00.000Z",
            "2026-12-15T10:05:00.000Z",
            "nsh",
            "2.1.42",
            15_i64,
            "/workspace/obelisk/.claude/projects/obelisk/sess-001.jsonl",
            "claude",
        ),
        (
            "codex:/workspace/obelisk:sess-002",
            "Port session timeline to Native Shell",
            "obelisk",
            "/workspace/obelisk",
            "2026-12-16T14:00:00.000Z",
            "2026-12-16T14:04:00.000Z",
            "nsh",
            "0.42.0",
            5_i64,
            "/workspace/obelisk/.codex/sessions/2026/12/16/rollout-sess-002.jsonl",
            "codex",
        ),
        (
            "pi:/workspace/dotfiles:sess-003",
            "Configure XDG paths and Spotlight exclusion",
            "dotfiles",
            "/workspace/dotfiles",
            "2026-12-16T08:45:00.000Z",
            "2026-12-16T08:55:00.000Z",
            "main",
            "0.9.1",
            2_i64,
            "/workspace/dotfiles/.pi/sessions/sess-003.jsonl",
            "pi",
        ),
        (
            "claude:/workspace/scratch:sess-quiet",
            "",
            "scratch",
            "/workspace/scratch",
            "2026-12-14T12:00:00.000Z",
            "2026-12-14T12:00:05.000Z",
            "main",
            "2.1.40",
            1_i64,
            "/workspace/scratch/.claude/projects/scratch/sess-quiet.jsonl",
            "claude",
        ),
    ];

    for (
        id,
        title,
        project,
        project_path,
        started_at,
        ended_at,
        git_branch,
        version,
        message_count,
        jsonl_path,
        source,
    ) in sessions
    {
        conn.execute(
            "INSERT OR REPLACE INTO sessions (
                id, title, project, project_path, started_at, ended_at, git_branch,
                version, message_count, jsonl_path, source, started_by
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, NULL)",
            params![
                id,
                title,
                project,
                project_path,
                started_at,
                ended_at,
                git_branch,
                version,
                message_count,
                jsonl_path,
                source,
            ],
        )
        .map_err(|err| format!("Failed seeding session {id}: {err}"))?;
    }

    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn insert_message(
    conn: &Connection,
    uuid: &str,
    session_id: &str,
    msg_type: &str,
    parent_uuid: Option<&str>,
    timestamp: &str,
    role: &str,
    text: Option<&str>,
    content_type: &str,
    is_meta: i64,
    visibility: &str,
    model: Option<&str>,
    is_sidechain: i64,
    agent_id: Option<&str>,
    input_tokens: Option<i64>,
    output_tokens: Option<i64>,
    cwd: Option<&str>,
    skill: Option<&str>,
    turn_duration_ms: Option<i64>,
    source: &str,
    harness_kind: Option<&str>,
) -> Result<(), String> {
    conn.execute(
        "INSERT OR REPLACE INTO messages (
            uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
            is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
            cwd, skill, turn_duration_ms, source, harness_kind
        ) VALUES (
            ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8,
            ?9, ?10, ?11, ?12, ?13, ?14, ?15,
            ?16, ?17, ?18, ?19, ?20
        )",
        params![
            uuid,
            session_id,
            msg_type,
            parent_uuid,
            timestamp,
            role,
            text,
            content_type,
            is_meta,
            visibility,
            model,
            is_sidechain,
            agent_id,
            input_tokens,
            output_tokens,
            cwd,
            skill,
            turn_duration_ms,
            source,
            harness_kind,
        ],
    )
    .map_err(|err| format!("Failed seeding message {uuid}: {err}"))?;
    Ok(())
}

fn seed_session_one_records(conn: &Connection) -> Result<(), String> {
    let sid = "claude:/workspace/obelisk:sess-001";
    let cwd = Some("/workspace/obelisk");
    let model = Some("claude-opus-4-6");

    // 1. User prompt asking for read-only WAL tuning with cache_size = -16000.
    insert_message(
        conn,
        "s1-msg-01-user",
        sid,
        "user",
        None,
        "2026-12-15T09:50:00.000Z",
        "user",
        Some("Tune our read-only SQLite WAL connection with cache_size = -16000 and verify FTS5 search."),
        "text",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    // 2. Assistant thinking record followed by assistant response + merged Read, Edit, and Bash calls.
    insert_message(
        conn,
        "s1-msg-02-think",
        sid,
        "assistant",
        Some("s1-msg-01-user"),
        "2026-12-15T09:50:04.000Z",
        "assistant",
        Some("We need query_only = ON, busy_timeout = 250, and cache_size = -16000 (~16 MiB ceiling) in db.rs."),
        "thinking",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    insert_message(
        conn,
        "s1-msg-03-ans",
        sid,
        "assistant",
        Some("s1-msg-02-think"),
        "2026-12-15T09:50:08.000Z",
        "assistant",
        Some("I will read `ext/obelisk-store/src/db.rs`, update the read-only WAL pragmas to `cache_size = -16000`, and run `cargo test`."),
        "text",
        0,
        "visible",
        model,
        0,
        None,
        Some(1480),
        Some(340),
        cwd,
        None,
        Some(4100),
        "claude",
        None,
    )?;

    // Merged Read, Edit, and Bash tool_use + tool_result turns.
    insert_message(
        conn,
        "s1-msg-04-tool-read",
        sid,
        "assistant",
        None,
        "2026-12-15T09:50:10.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-05-res-read",
        sid,
        "user",
        None,
        "2026-12-15T09:50:11.000Z",
        "user",
        Some(""),
        "tool_result",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    insert_message(
        conn,
        "s1-msg-06-tool-edit",
        sid,
        "assistant",
        None,
        "2026-12-15T09:50:14.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-07-res-edit",
        sid,
        "user",
        None,
        "2026-12-15T09:50:15.000Z",
        "user",
        Some(""),
        "tool_result",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    insert_message(
        conn,
        "s1-msg-08-tool-bash",
        sid,
        "assistant",
        None,
        "2026-12-15T09:50:18.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-09-res-bash",
        sid,
        "user",
        None,
        "2026-12-15T09:50:22.000Z",
        "user",
        Some(""),
        "tool_result",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    // 3. Visible system/meta checkpoint message (keeps subsequent Skill card standalone).
    insert_message(
        conn,
        "s1-msg-10-meta",
        sid,
        "system",
        None,
        "2026-12-15T09:52:00.000Z",
        "system",
        Some("Session context checkpointed"),
        "text",
        1,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        Some("checkpoint"),
    )?;

    // 4. Standalone Skill tool call (presentation = "skill") + skill_instructions message.
    insert_message(
        conn,
        "s1-msg-11-skill",
        sid,
        "assistant",
        None,
        "2026-12-15T09:53:00.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        Some("nsh-performance"),
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-12-res-skill",
        sid,
        "user",
        None,
        "2026-12-15T09:53:01.000Z",
        "user",
        Some(""),
        "tool_result",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-13-skill-md",
        sid,
        "user",
        None,
        "2026-12-15T09:53:02.000Z",
        "user",
        Some("# NSH Performance Rules\nBatch operations across QuickJS."),
        "skill_instructions",
        1,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        Some("nsh-performance"),
        None,
        "claude",
        Some("skill_instructions"),
    )?;

    // 5. Agent & Workflow orchestration tool calls + results.
    insert_message(
        conn,
        "s1-msg-14-orchestrate",
        sid,
        "assistant",
        None,
        "2026-12-15T09:55:00.000Z",
        "assistant",
        Some("Running the ADR-0007 reviewer subagent and Stage 1 verification workflow."),
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        Some(960),
        Some(210),
        cwd,
        None,
        Some(2750),
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-15-res-orchestrate",
        sid,
        "user",
        None,
        "2026-12-15T09:56:30.000Z",
        "user",
        Some(""),
        "tool_result",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;

    // 6. Subagent `agent-audit-1` conversation (2 visible messages + 1 tool call + result).
    insert_message(
        conn,
        "s1-sub-01-user",
        sid,
        "user",
        None,
        "2026-12-15T09:55:05.000Z",
        "user",
        Some("Audit session_detail.rs for ADR-0007 conformance and rowid tool_call ordering."),
        "text",
        0,
        "visible",
        None,
        1,
        Some("agent-audit-1"),
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-sub-02-ans",
        sid,
        "assistant",
        Some("s1-sub-01-user"),
        "2026-12-15T09:55:12.000Z",
        "assistant",
        Some("Confirmed: zero provider switches and tool_calls preserve insertion order via ORDER BY tc.rowid."),
        "text",
        0,
        "visible",
        model,
        1,
        Some("agent-audit-1"),
        Some(1800),
        Some(1400),
        cwd,
        None,
        Some(840),
        "claude",
        None,
    )?;

    // 7. Superseded `inactive` and `hidden` messages (must NEVER appear in timeline or default FTS).
    insert_message(
        conn,
        "s1-msg-inactive",
        sid,
        "assistant",
        None,
        "2026-12-15T09:51:00.000Z",
        "assistant",
        Some("INACTIVE_SUPERSEDED_SECRET that was rewound before WAL watcher"),
        "text",
        0,
        "inactive",
        model,
        0,
        None,
        Some(300),
        Some(90),
        cwd,
        None,
        None,
        "claude",
        None,
    )?;
    insert_message(
        conn,
        "s1-msg-hidden",
        sid,
        "user",
        None,
        "2026-12-15T09:51:05.000Z",
        "user",
        Some("HIDDEN_TRANSPORT_ENVELOPE_PAYLOAD suppressed from all standard queries"),
        "text",
        1,
        "hidden",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "claude",
        Some("environment"),
    )?;

    // Tool calls in insertion order (`Read`, `Edit`, `Bash`, `Skill`, `Agent`, `Workflow`, plus subagent `Read`).
    let edit_input = serde_json::json!({
        "file_path": "ext/obelisk-store/src/db.rs",
        "old_string": "    conn.pragma_update(None, \"cache_size\", -2000)?;",
        "new_string": "    conn.pragma_update(None, \"busy_timeout\", 250)?;\n    conn.pragma_update(None, \"cache_size\", -16000)?;"
    })
    .to_string();

    let tool_calls = [
        (
            "call-s1-read",
            "s1-msg-04-tool-read",
            "Read",
            "default",
            "{\"file_path\":\"ext/obelisk-store/src/db.rs\"}".to_string(),
            Some("ext/obelisk-store/src/db.rs"),
        ),
        (
            "call-s1-edit",
            "s1-msg-06-tool-edit",
            "Edit",
            "default",
            edit_input,
            Some("ext/obelisk-store/src/db.rs"),
        ),
        (
            "call-s1-bash",
            "s1-msg-08-tool-bash",
            "Bash",
            "default",
            "{\"command\":\"cargo test\",\"description\":\"Run obelisk-store test suite\"}".to_string(),
            None,
        ),
        (
            "call-s1-skill",
            "s1-msg-11-skill",
            "Skill",
            "skill",
            "{\"skill\":\"nsh-performance\"}".to_string(),
            None,
        ),
        (
            "call-subagent-1",
            "s1-msg-14-orchestrate",
            "Agent",
            "default",
            "{\"description\":\"Audit ADR-0007 conformance\",\"subagent_type\":\"reviewer\"}".to_string(),
            None,
        ),
        (
            "call-wf-1",
            "s1-msg-14-orchestrate",
            "Workflow",
            "default",
            "{\"workflow_name\":\"stage1-verify\"}".to_string(),
            None,
        ),
        (
            "call-sub-1",
            "s1-sub-02-ans",
            "Read",
            "default",
            "{\"file_path\":\"ext/obelisk-store/src/session_detail.rs\"}".to_string(),
            Some("ext/obelisk-store/src/session_detail.rs"),
        ),
    ];

    for (id, msg_uuid, name, presentation, input_json, file_path) in tool_calls {
        conn.execute(
            "INSERT OR REPLACE INTO tool_calls (
                id, message_uuid, session_id, name, presentation, input_json, file_path
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![id, msg_uuid, sid, name, presentation, input_json, file_path],
        )
        .map_err(|err| format!("Failed seeding tool_call {id}: {err}"))?;
    }

    let tool_results = [
        (
            "call-s1-read",
            "s1-msg-05-res-read",
            "pub fn configure_readonly(conn: &Connection) -> rusqlite::Result<()> {\n    conn.pragma_update(None, \"cache_size\", -2000)?;\n    Ok(())\n}",
            Some("ext/obelisk-store/src/db.rs"),
            0_i64,
        ),
        (
            "call-s1-edit",
            "s1-msg-07-res-edit",
            "Updated ext/obelisk-store/src/db.rs (+2 -1)",
            Some("ext/obelisk-store/src/db.rs"),
            0_i64,
        ),
        (
            "call-s1-bash",
            "s1-msg-09-res-bash",
            "test result: ok. 12 passed",
            None,
            0_i64,
        ),
        (
            "call-s1-skill",
            "s1-msg-12-res-skill",
            "Loaded skill: nsh-performance",
            None,
            0_i64,
        ),
        (
            "call-subagent-1",
            "s1-msg-15-res-orchestrate",
            "ADR-0007 audit passed with zero provider branches.",
            None,
            0_i64,
        ),
        (
            "call-wf-1",
            "s1-msg-15-res-orchestrate",
            "Workflow wf-run-1 (stage1-verify) completed across 2 agents.",
            None,
            0_i64,
        ),
        (
            "call-sub-1",
            "s1-sub-02-ans",
            "// Canonical ADR-0007 Session Detail assembler (zero provider branching)",
            Some("ext/obelisk-store/src/session_detail.rs"),
            0_i64,
        ),
    ];

    for (tool_use_id, msg_uuid, content, file_path, is_error) in tool_results {
        conn.execute(
            "INSERT OR REPLACE INTO tool_results (
                tool_use_id, message_uuid, session_id, content, file_path, is_error
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            params![tool_use_id, msg_uuid, sid, content, file_path, is_error],
        )
        .map_err(|err| format!("Failed seeding tool_result {tool_use_id}: {err}"))?;
    }

    // Subagent record linked to `call-subagent-1`.
    conn.execute(
        "INSERT OR REPLACE INTO subagents (
            agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            "agent-audit-1",
            sid,
            "call-subagent-1",
            "reviewer",
            "Audit ADR-0007 conformance",
            840_i64,
            3200_i64,
        ],
    )
    .map_err(|err| format!("Failed seeding subagent agent-audit-1: {err}"))?;

    // Workflow record linked to `call-wf-1` + 2 `workflow_agents`.
    conn.execute(
        "INSERT OR REPLACE INTO workflows (
            run_id, session_id, parent_tool_use_id, task_id, script, result_json,
            timestamp, agent_count, duration_ms, total_tokens, status, workflow_name
        ) VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
        params![
            "wf-run-1",
            sid,
            "call-wf-1",
            "task-stage1-verify",
            "{\"ok\":true}",
            "2026-12-15T09:56:00.000Z",
            2_i64,
            1920_i64,
            6800_i64,
            "complete",
            "stage1-verify",
        ],
    )
    .map_err(|err| format!("Failed seeding workflow wf-run-1: {err}"))?;

    let wf_agents = [
        (
            "wf-agent-schema",
            "verify",
            "Schema & WAL Auditor",
            "claude-sonnet-4-6",
            "complete",
            910_i64,
            3100_i64,
            4_i64,
        ),
        (
            "wf-agent-fts",
            "verify",
            "FTS5 & Visibility Verifier",
            "claude-sonnet-4-6",
            "complete",
            1010_i64,
            3700_i64,
            5_i64,
        ),
    ];

    for (agent_id, phase, label, wf_model, state, duration_ms, tokens, tool_calls_count) in wf_agents
    {
        conn.execute(
            "INSERT OR REPLACE INTO workflow_agents (
                agent_id, run_id, session_id, agent_type, description, phase,
                label, model, state, duration_ms, tokens, tool_calls
            ) VALUES (?1, 'wf-run-1', ?2, 'verifier', ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![
                agent_id,
                sid,
                label,
                phase,
                label,
                wf_model,
                state,
                duration_ms,
                tokens,
                tool_calls_count,
            ],
        )
        .map_err(|err| format!("Failed seeding workflow_agent {agent_id}: {err}"))?;
    }

    // Summaries: one visible, one inactive.
    conn.execute(
        "INSERT OR REPLACE INTO summaries (
            id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
        ) VALUES (?1, ?2, ?3, ?4, ?5, 'visible', 920, 110)",
        params![
            "sum-s1-visible",
            sid,
            "2026-12-15T10:05:00.000Z",
            "claude:compact_summary",
            "Completed read-only WAL store design.",
        ],
    )
    .map_err(|err| format!("Failed seeding visible summary: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO summaries (
            id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
        ) VALUES (?1, ?2, ?3, ?4, ?5, 'inactive', 410, 65)",
        params![
            "sum-s1-inactive",
            sid,
            "2026-12-15T09:51:30.000Z",
            "claude:compact_summary",
            "Superseded early summary draft.",
        ],
    )
    .map_err(|err| format!("Failed seeding inactive summary: {err}"))?;

    Ok(())
}

fn seed_session_two_records(conn: &Connection) -> Result<(), String> {
    let sid = "codex:/workspace/obelisk:sess-002";
    let cwd = Some("/workspace/obelisk");
    let model = Some("gpt-5.3-codex");

    insert_message(
        conn,
        "codex-user-1",
        sid,
        "user",
        None,
        "2026-12-16T14:00:00.000Z",
        "user",
        Some("Port the session timeline view to Native Shell and wire DiffView for patches."),
        "text",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "codex",
        None,
    )?;

    // `codex-ans-1` and `codex-ans-1:think` share the exact timestamp so `(timestamp, uuid)` sorts
    // `codex-ans-1` before `codex-ans-1:think`, exercising Pass 1 `:think` parent attachment!
    insert_message(
        conn,
        "codex-ans-1",
        sid,
        "assistant",
        Some("codex-user-1"),
        "2026-12-16T14:00:05.000Z",
        "assistant",
        Some("Applying the Native Shell timeline update to `App.tsx` and verifying the build token."),
        "text",
        0,
        "visible",
        model,
        0,
        None,
        Some(1120),
        Some(290),
        cwd,
        None,
        Some(3400),
        "codex",
        None,
    )?;

    insert_message(
        conn,
        "codex-ans-1:think",
        sid,
        "assistant",
        Some("codex-ans-1"),
        "2026-12-16T14:00:05.000Z",
        "assistant",
        Some("Use virtualized List rows and pass unified patch headers directly into CodeDiff."),
        "thinking",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "codex",
        None,
    )?;

    insert_message(
        conn,
        "codex-tool-1",
        sid,
        "assistant",
        None,
        "2026-12-16T14:00:08.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "codex",
        None,
    )?;

    insert_message(
        conn,
        "codex-tool-2",
        sid,
        "assistant",
        None,
        "2026-12-16T14:00:12.000Z",
        "assistant",
        None,
        "tool_use",
        0,
        "visible",
        model,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "codex",
        None,
    )?;

    let codex_patch_json = serde_json::to_string(
        "*** Begin Patch\n\
         *** Update File: App.tsx\n\
         @@\n\
         -const CATALOGUE_LIMIT = 50;\n\
         +const CATALOGUE_LIMIT = 100;\n\
         +const LIVE_WAL_WATCH = true;\n\
          export default function App() {\n\
         *** End Patch",
    )
    .map_err(|err| format!("Failed serializing Codex patch JSON: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO tool_calls (
            id, message_uuid, session_id, name, presentation, input_json, file_path
        ) VALUES (?1, ?2, ?3, 'apply_patch', 'default', ?4, NULL)",
        params!["call-codex-patch-1", "codex-tool-1", sid, codex_patch_json],
    )
    .map_err(|err| format!("Failed seeding call-codex-patch-1: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO tool_results (
            tool_use_id, message_uuid, session_id, content, file_path, is_error
        ) VALUES (?1, ?2, ?3, ?4, NULL, 0)",
        params![
            "call-codex-patch-1",
            "codex-tool-1",
            sid,
            "Success. Updated the following files:\nM App.tsx",
        ],
    )
    .map_err(|err| format!("Failed seeding result for call-codex-patch-1: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO tool_calls (
            id, message_uuid, session_id, name, presentation, input_json, file_path
        ) VALUES (?1, ?2, ?3, 'exec_command', 'default', ?4, NULL)",
        params![
            "call-codex-cmd-1",
            "codex-tool-2",
            sid,
            "{\"cmd\":\"nsh check --release-token\"}",
        ],
    )
    .map_err(|err| format!("Failed seeding call-codex-cmd-1: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO tool_results (
            tool_use_id, message_uuid, session_id, content, file_path, is_error
        ) VALUES (?1, ?2, ?3, ?4, NULL, 1)",
        params![
            "call-codex-cmd-1",
            "codex-tool-2",
            sid,
            "Exit code 1: missing token",
        ],
    )
    .map_err(|err| format!("Failed seeding failed tool_result call-codex-cmd-1: {err}"))?;

    Ok(())
}

fn seed_session_three_records(conn: &Connection) -> Result<(), String> {
    let sid = "pi:/workspace/dotfiles:sess-003";
    let cwd = Some("/workspace/dotfiles");

    insert_message(
        conn,
        "pi-user-1",
        sid,
        "user",
        None,
        "2026-12-16T08:45:00.000Z",
        "user",
        Some("How should we configure OBELISK_USE_XDG=1 and .metadata_never_index across macOS and Linux?"),
        "text",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        cwd,
        None,
        None,
        "pi",
        None,
    )?;

    insert_message(
        conn,
        "pi-ans-1",
        sid,
        "assistant",
        Some("pi-user-1"),
        "2026-12-16T08:45:10.000Z",
        "assistant",
        Some("Set `OBELISK_USE_XDG=1` when `~/.obelisk` is absent so `settings.json` stays in `XDG_CONFIG_HOME/obelisk` and `obelisk.sqlite` lives in `XDG_DATA_HOME/obelisk`. 启用 .metadata_never_index 防止 Spotlight 索引 WAL。"),
        "text",
        0,
        "visible",
        Some("gemini-3.1-pro"),
        0,
        None,
        Some(640),
        Some(195),
        cwd,
        None,
        Some(1850),
        "pi",
        None,
    )?;

    Ok(())
}

fn seed_session_four_records(conn: &Connection) -> Result<(), String> {
    let sid = "claude:/workspace/scratch:sess-quiet";

    insert_message(
        conn,
        "quiet-user-1",
        sid,
        "user",
        None,
        "2026-12-14T12:00:00.000Z",
        "user",
        Some("ping scratch workspace"),
        "text",
        0,
        "visible",
        None,
        0,
        None,
        None,
        None,
        Some("/workspace/scratch"),
        None,
        None,
        "claude",
        None,
    )?;

    Ok(())
}

fn seed_memories(conn: &Connection, mem1_path: &Path, mem3_path: &Path) -> Result<(), String> {
    let mem1_path_str = mem1_path.to_string_lossy().into_owned();
    let mem3_path_str = mem3_path.to_string_lossy().into_owned();

    conn.execute(
        "INSERT OR REPLACE INTO memories (
            id, session_id, project, message_start, message_end, path, anchors,
            summary, created_at, deleted_at, deleted_reason
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL, NULL)",
        params![
            "mem-001",
            "claude:/workspace/obelisk:sess-001",
            "obelisk",
            "s1-msg-01-user",
            "s1-msg-03-ans",
            mem1_path_str,
            "{\"messages\":[\"s1-msg-01-user\",\"s1-msg-03-ans\"]}",
            "Read-only WAL pragma contract for Stage 1 native viewers",
            "2026-12-15T10:00:00.000Z",
        ],
    )
    .map_err(|err| format!("Failed seeding mem-001: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO memories (
            id, session_id, project, message_start, message_end, path, anchors,
            summary, created_at, deleted_at, deleted_reason
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL, ?7, ?8, NULL, NULL)",
        params![
            "mem-002",
            "pi:/workspace/dotfiles:sess-003",
            "dotfiles",
            "pi-user-1",
            "pi-ans-1",
            "/nonexistent/moved-machine/xdg-layout.md",
            "XDG split layout keeps settings in XDG_CONFIG_HOME and SQLite in XDG_DATA_HOME",
            "2026-12-16T09:00:00.000Z",
        ],
    )
    .map_err(|err| format!("Failed seeding mem-002: {err}"))?;

    conn.execute(
        "INSERT OR REPLACE INTO memories (
            id, session_id, project, message_start, message_end, path, anchors,
            summary, created_at, deleted_at, deleted_reason
        ) VALUES (?1, ?2, ?3, NULL, NULL, ?4, NULL, ?5, ?6, ?7, ?8)",
        params![
            "mem-003",
            "claude:/workspace/obelisk:sess-001",
            "obelisk",
            mem3_path_str,
            "Deprecated draft before ADR 0007",
            "2026-12-10T08:00:00.000Z",
            "2026-12-16T18:30:00.000Z",
            "Superseded by ADR 0007 canonical seam",
        ],
    )
    .map_err(|err| format!("Failed seeding mem-003: {err}"))?;

    Ok(())
}

fn seed_index_state(conn: &Connection) -> Result<(), String> {
    // Epoch millisecond markers matching `writeIndexMarker` in `app/src/main/indexer.ts`.
    let markers = [
        ("__app_last_successful_build__", 1_797_444_300_000.0_f64),
        ("__app_heartbeat__", 1_797_444_360_000.0_f64),
    ];

    for (key, mtime_ms) in markers {
        conn.execute(
            "INSERT OR REPLACE INTO index_state (
                jsonl_path, mtime, lines_processed, replay_required, cursor
            ) VALUES (?1, ?2, 0, 0, NULL)",
            params![key, mtime_ms],
        )
        .map_err(|err| format!("Failed seeding index_state marker {key}: {err}"))?;
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session_detail::{
        query_full_tool_call, query_message_full_text, query_session_detail, query_subagent_detail,
    };

    #[test]
    fn seeded_fixture_round_trips_all_sessions_subagents_diffs_and_live_turns() {
        let home = create_seeded_temp_home().expect("seed temp home");
        let home_path = Path::new(&home);
        let db_path = home_path.join("obelisk.sqlite");
        assert!(db_path.exists());

        let conn = Connection::open(&db_path).expect("open seeded db");

        // Session 1 verification
        let s1 = query_session_detail(&conn, "claude:/workspace/obelisk:sess-001")
            .expect("query session 1");
        assert_eq!(
            s1.session.as_ref().map(|s| s.title.as_str()),
            Some("Optimize SQLite WAL reader and FTS5 search")
        );
        assert_eq!(s1.summaries.len(), 1);
        assert_eq!(s1.summaries[0].content, "Completed read-only WAL store design.");
        assert_eq!(s1.subagents.len(), 1);
        assert_eq!(s1.workflows.len(), 1);
        assert_eq!(s1.workflows[0].agents.len(), 2);

        // Inactive & hidden messages must never appear in timeline or full-text lookup
        for item in &s1.messages {
            let body = item.text.as_deref().unwrap_or("");
            assert!(!body.contains("INACTIVE_SUPERSEDED_SECRET"));
            assert!(!body.contains("HIDDEN_TRANSPORT_ENVELOPE_PAYLOAD"));
        }
        assert_eq!(
            query_message_full_text(&conn, "s1-msg-inactive").expect("inactive lookup"),
            None
        );
        assert_eq!(
            query_message_full_text(&conn, "s1-msg-hidden").expect("hidden lookup"),
            None
        );
        assert!(
            query_message_full_text(&conn, "s1-msg-01-user")
                .expect("visible lookup")
                .is_some()
        );

        // Verify Read, Edit, Bash insertion order and Rust diff extraction on s1-msg-03-ans
        let ans_turn = s1
            .messages
            .iter()
            .find(|m| m.uuid == "s1-msg-03-ans")
            .expect("s1-msg-03-ans turn");
        assert!(ans_turn.thinking.is_some());
        let call_names: Vec<&str> = ans_turn.tool_calls.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(call_names, vec!["Read", "Edit", "Bash"]);
        let edit_diff = ans_turn.tool_calls[1].diff.as_ref().expect("Edit diff");
        assert_eq!(edit_diff.language.as_deref(), Some("rust"));
        assert_eq!(edit_diff.added_lines, 2);
        assert_eq!(edit_diff.deleted_lines, 1);

        // Verify standalone Skill card with skill_md
        let skill_turn = s1
            .messages
            .iter()
            .find(|m| m.uuid == "s1-msg-11-skill")
            .expect("standalone skill turn");
        assert_eq!(skill_turn.tool_calls.len(), 1);
        assert_eq!(skill_turn.tool_calls[0].presentation, "skill");
        assert_eq!(
            skill_turn.skill_md.as_deref(),
            Some("# NSH Performance Rules\nBatch operations across QuickJS.")
        );

        // Verify subagent timeline
        let sub = query_subagent_detail(&conn, "claude:/workspace/obelisk:sess-001", "agent-audit-1")
            .expect("query subagent detail");
        assert_eq!(sub.messages.len(), 2);
        assert_eq!(sub.messages[1].tool_calls.len(), 1);
        assert!(sub.messages[1].tool_calls[0].has_result);

        // Session 2 verification (:think + Begin Patch + failed command)
        let s2 = query_session_detail(&conn, "codex:/workspace/obelisk:sess-002")
            .expect("query session 2");
        let codex_turn = s2
            .messages
            .iter()
            .find(|m| m.uuid == "codex-ans-1")
            .expect("codex-ans-1");
        assert!(codex_turn.thinking.is_some());
        assert_eq!(codex_turn.tool_calls.len(), 2);
        assert!(codex_turn.tool_calls[0].diff.as_ref().is_some_and(|d| d.patch.is_some()));
        assert!(codex_turn.tool_calls[1].is_error);

        // Full tool call on-demand fetch
        let full_cmd = query_full_tool_call(
            &conn,
            "codex:/workspace/obelisk:sess-002",
            "call-codex-cmd-1",
        )
        .expect("query full tool call")
        .expect("found call-codex-cmd-1");
        assert!(full_cmd.is_error);
        assert_eq!(
            full_cmd.result_content.as_deref(),
            Some("Exit code 1: missing token")
        );

        // Live turn append + mock CLI + cleanup
        append_live_turn(
            home_path,
            "claude:/workspace/obelisk:sess-001",
            "s1-live-turn-1",
            "Live WAL update delivered",
        )
        .expect("append live turn");

        let s1_after = query_session_detail(&conn, "claude:/workspace/obelisk:sess-001")
            .expect("re-query session 1");
        assert_eq!(
            s1_after.messages.last().and_then(|m| m.text.as_deref()),
            Some("Live WAL update delivered")
        );

        let cli_path = write_mock_obelisk_cli(home_path).expect("write mock cli");
        assert!(Path::new(&cli_path).exists());

        drop(conn);
        cleanup_seeded_temp_home(home_path).expect("cleanup temp home");
        assert!(!home_path.exists());
    }
}
