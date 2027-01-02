#!/usr/bin/env python3
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only
"""Generate a deterministic SQLite WAL benchmark database for Obelisk Coffee."""

from __future__ import annotations

import datetime as dt
import json
import sqlite3
import sys
from pathlib import Path

SOURCES = ("claude", "codex", "cursor")
PROJECTS = ("obelisk", "alpha", "beta", "gamma", "delta", "epsilon")
BRANCHES = ("main", "coffee", "feat/timeline", "fix/fts-jump", "chore/bench")
MODELS = ("claude-sonnet-4-20250514", "gpt-5-codex", "claude-opus-4-20250514")
TITLED_COUNT = 1200
QUIET_COUNT = 3
RICH_START = 1180


def iso(base: dt.datetime, minutes: int = 0, seconds: int = 0) -> str:
    value = base + dt.timedelta(minutes=minutes, seconds=seconds)
    return value.strftime("%Y-%m-%dT%H:%M:%SZ")


def remove_existing(db_path: Path) -> None:
    for suffix in ("", "-wal", "-shm"):
        candidate = Path(f"{db_path}{suffix}")
        if candidate.exists():
            candidate.unlink()


def seed_rich_session(
    conn: sqlite3.Connection,
    session_index: int,
    sid: str,
    source: str,
    project: str,
    started: dt.datetime,
) -> int:
    """Insert a rich transcript covering every Coffee timeline card type."""
    harness_kind = source
    model = MODELS[session_index % len(MODELS)]
    cwd = f"/Users/bench/src/{project}"
    msg_rows: list[tuple] = []
    tc_rows: list[tuple] = []
    tr_rows: list[tuple] = []

    def add_msg(
        uuid: str,
        msg_type: str,
        parent_uuid: str | None,
        offset_s: int,
        role: str | None,
        text: str | None,
        content_type: str,
        *,
        is_meta: int = 0,
        agent_id: str | None = None,
        in_tok: int | None = None,
        out_tok: int | None = None,
        skill: str | None = None,
        turn_ms: int | None = None,
    ) -> None:
        msg_rows.append(
            (
                uuid,
                sid,
                msg_type,
                parent_uuid,
                iso(started, seconds=offset_s),
                role,
                text,
                content_type,
                is_meta,
                "visible",
                model if msg_type == "assistant" else None,
                0,
                agent_id,
                in_tok,
                out_tok,
                cwd,
                skill,
                turn_ms,
                source,
                harness_kind,
            )
        )

    def add_tc(
        tc_id: str,
        msg_uuid: str,
        name: str,
        input_obj: dict,
        *,
        presentation: str = "default",
        file_path: str | None = None,
    ) -> None:
        tc_rows.append(
            (
                tc_id,
                msg_uuid,
                sid,
                name,
                presentation,
                json.dumps(input_obj, separators=(",", ":")),
                file_path,
            )
        )

    def add_tr(
        tc_id: str,
        msg_uuid: str,
        content: str,
        *,
        file_path: str | None = None,
        is_error: int = 0,
    ) -> None:
        tr_rows.append((tc_id, msg_uuid, sid, content, file_path, is_error))

    # 1. User prompt.
    u1 = f"{sid}-u1"
    add_msg(
        u1,
        "user",
        None,
        5,
        "user",
        f"Audit `native/coffee/src/viewer.rs` for session {sid} in {project} and summarize benchmark bottlenecks.",
        "text",
    )

    # 2. Standalone thinking block (placed immediately before is_meta so it stays standalone).
    t_standalone = f"{sid}-think-standalone"
    add_msg(
        t_standalone,
        "assistant",
        u1,
        12,
        "assistant",
        "Check virtualized row height caching first, then verify anchor preservation across WAL refreshes.",
        "thinking",
        in_tok=320,
        out_tok=95,
    )

    # 3. Meta record (is_meta = 1).
    m_meta = f"{sid}-meta"
    add_msg(
        m_meta,
        "user",
        t_standalone,
        15,
        "user",
        "<system-reminder>Workspace policy: open SQLite databases strictly read-only in viewer mode.</system-reminder>",
        "text",
        is_meta=1,
    )

    # 4. Standalone Skill tool call (presentation = 'skill').
    m_skill = f"{sid}-skill"
    tc_skill = f"{sid}-tc-skill"
    add_msg(
        m_skill,
        "assistant",
        m_meta,
        22,
        "assistant",
        "",
        "tool_use",
        skill="obelisk",
        in_tok=410,
        out_tok=48,
    )
    add_tc(
        tc_skill,
        m_skill,
        "Skill",
        {"skill": "obelisk", "args": f"inspect {project}"},
        presentation="skill",
    )
    add_tr(
        tc_skill,
        m_skill,
        "Loaded obelisk skill guidance for bounded session retrieval.",
    )

    # 5. Assistant markdown reply with attached inline thinking.
    m_md = f"{sid}-md"
    m_md_think = f"{m_md}:thinking"
    markdown_body = "\n".join(
        [
            f"# Performance Notes ({project})",
            "",
            "## Findings",
            f"Measured `{sid}` using read-only WAL snapshots.",
            "",
            "- Keep `timeline_heights` cached per row index.",
            "- Recompute only the toggled disclosure card on click.",
            "",
            "1. Measure visible rows with `measure_timeline_item`.",
            "2. Preserve scroll anchor across live WAL notifications.",
            "",
            "> Never touch `$HOME/.obelisk` from automated parity tests.",
            "",
            "```rust",
            "let height = measure_timeline_item(item, &expanded_keys, pane_w);",
            "total_height += height;",
            "```",
            "",
            "---",
            "",
            "### Next Step",
            "Verify `Edit`, `Bash`, `exec`, `Read`, `Grep`, `Agent`, and `Workflow` cards.",
        ]
    )
    add_msg(
        m_md,
        "assistant",
        m_skill,
        35,
        "assistant",
        markdown_body,
        "text",
        in_tok=1240,
        out_tok=380,
        turn_ms=1420 + (session_index % 17) * 55,
    )
    add_msg(
        m_md_think,
        "assistant",
        m_md,
        34,
        "assistant",
        "Structuring the response with headings, lists, inline code, quote, code block, and rule.",
        "thinking",
    )

    # 6. Read file content tool call.
    m_read = f"{sid}-read"
    tc_read = f"{sid}-tc-read"
    read_path = f"{cwd}/src/viewer.rs"
    add_msg(m_read, "assistant", m_md, 48, "assistant", "", "tool_use", in_tok=640, out_tok=60)
    add_tc(tc_read, m_read, "Read", {"file_path": read_path}, file_path=read_path)
    add_tr(
        tc_read,
        m_read,
        "\n".join(
            [
                "1: pub const PAGE: usize = 100;",
                "2: pub const MAX_PAGES: usize = 8;",
                "3: pub struct Viewer {",
                "4:     pub total: usize,",
                "5:     pub selected: Option<String>,",
                "6: }",
            ]
        ),
        file_path=read_path,
    )

    # 7. Edit diff tool call.
    m_edit = f"{sid}-edit"
    tc_edit = f"{sid}-tc-edit"
    edit_path = f"{cwd}/src/theme.rs"
    add_msg(m_edit, "assistant", m_read, 62, "assistant", "", "tool_use", in_tok=700, out_tok=110)
    add_tc(
        tc_edit,
        m_edit,
        "Edit",
        {
            "file_path": edit_path,
            "old_string": "pub const SIDEBAR_W: f32 = 340.0;\npub const ROW_H: f32 = 48.0;\n",
            "new_string": "pub const SIDEBAR_W: f32 = 370.0;\npub const ROW_H: f32 = 52.0;\npub const MAX_INLINE_LINES: usize = 24;\n",
        },
        file_path=edit_path,
    )
    add_tr(tc_edit, m_edit, f"Updated {edit_path} (1 replacement).", file_path=edit_path)

    # 8. Bash terminal tool call with 40-line output.
    m_bash = f"{sid}-bash"
    tc_bash = f"{sid}-tc-bash"
    forty_lines = "\n".join(
        f"line {n:02d}: bench[{sid}] ok elapsed={n * 3}us project={project}"
        for n in range(1, 41)
    )
    add_msg(m_bash, "assistant", m_edit, 78, "assistant", "", "tool_use", in_tok=760, out_tok=85)
    add_tc(
        tc_bash,
        m_bash,
        "Bash",
        {
            "command": f"python3 bench/check.py --session {sid} --lines 40",
            "description": "Collect 40-line benchmark trace output",
        },
    )
    add_tr(tc_bash, m_bash, forty_lines)

    # 9. CodeAct exec tool call.
    m_exec = f"{sid}-exec"
    tc_exec = f"{sid}-tc-exec"
    codeact_output = json.dumps(
        [
            {
                "type": "input_text",
                "text": (
                    f"Script completed with cell ID cell-{session_index}\n"
                    "Wall time 0.14s\n"
                    "Output:\n"
                    + json.dumps(
                        {"session": sid, "project": project, "matches": 42, "ok": True},
                        separators=(",", ":"),
                    )
                ),
            }
        ],
        separators=(",", ":"),
    )
    add_msg(m_exec, "assistant", m_bash, 92, "assistant", "", "tool_use", in_tok=810, out_tok=92)
    add_tc(
        tc_exec,
        m_exec,
        "exec",
        {
            "code": (
                f'const rows = await obelisk.search({{ query: "{project}", limit: 10 }});\n'
                "return { count: rows.length, ok: true };"
            )
        },
    )
    add_tr(tc_exec, m_exec, codeact_output)

    # 10. Structured tool call (Grep).
    m_grep = f"{sid}-grep"
    tc_grep = f"{sid}-tc-grep"
    add_msg(m_grep, "assistant", m_exec, 108, "assistant", "", "tool_use", in_tok=840, out_tok=64)
    add_tc(
        tc_grep,
        m_grep,
        "Grep",
        {"pattern": "measure_timeline_item", "path": f"{cwd}/src", "glob": "*.rs"},
    )
    add_tr(
        tc_grep,
        m_grep,
        json.dumps(
            {
                "matches": [
                    {"file": "src/viewer.rs", "line": 212},
                    {"file": "src/timeline_view.rs", "line": 44},
                ],
                "total": 2,
            },
            separators=(",", ":"),
        ),
    )

    # 11. Subagent call with dedicated child messages.
    m_agent = f"{sid}-agent"
    tc_agent = f"{sid}-tc-agent"
    agent_id = f"{sid}-sa-1"
    add_msg(m_agent, "assistant", m_grep, 125, "assistant", "", "tool_use", in_tok=900, out_tok=75)
    add_tc(
        tc_agent,
        m_agent,
        "Agent",
        {"description": f"Verify parity cases for {project}", "subagent_type": "verifier"},
    )
    add_tr(tc_agent, m_agent, f"Subagent {agent_id} completed verification with 0 regressions.")
    conn.execute(
        """
        INSERT INTO subagents (
          agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
        (agent_id, sid, tc_agent, "verifier", f"Verify parity cases for {project}", 4250, 3120),
    )
    add_msg(
        f"{agent_id}-u1",
        "user",
        None,
        126,
        "user",
        f"Check scroll anchor offsets and disclosure heights in {sid}.",
        "text",
        agent_id=agent_id,
    )
    add_msg(
        f"{agent_id}-a1",
        "assistant",
        f"{agent_id}-u1",
        134,
        "assistant",
        "Verified: anchor row stays pinned within 0.0px after WAL reload.",
        "text",
        agent_id=agent_id,
        in_tok=1820,
        out_tok=1300,
    )

    # 12. Workflow call with multi-phase workflow_agents.
    m_wf = f"{sid}-workflow"
    tc_wf = f"{sid}-tc-workflow"
    run_id = f"{sid}-wf-1"
    add_msg(m_wf, "assistant", m_agent, 150, "assistant", "", "tool_use", in_tok=980, out_tok=88)
    add_tc(
        tc_wf,
        m_wf,
        "Workflow",
        {"name": "parity-sweep", "phases": ["discover", "implement", "verify"]},
    )
    add_tr(tc_wf, m_wf, json.dumps({"run_id": run_id, "status": "completed"}))
    conn.execute(
        """
        INSERT INTO workflows (
          run_id, session_id, parent_tool_use_id, task_id, script, result_json,
          timestamp, agent_count, duration_ms, total_tokens, status, workflow_name
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            run_id,
            sid,
            tc_wf,
            f"task-{session_index}",
            "pipeline(['discover', 'implement', 'verify'])",
            json.dumps({"passed": 3, "failed": 0}),
            iso(started, seconds=150),
            3,
            11800,
            8450,
            "completed",
            "parity-sweep",
        ),
    )
    phases = (
        ("discover", "Scan schema and fixtures", "completed", 2100, 1950, 4),
        ("implement", "Update Coffee viewer cards", "completed", 6400, 4300, 9),
        ("verify", "Run parity and layout checks", "completed", 3300, 2200, 5),
    )
    for idx, (phase, label, state, dur_ms, toks, calls) in enumerate(phases, start=1):
        conn.execute(
            """
            INSERT INTO workflow_agents (
              agent_id, run_id, session_id, agent_type, description,
              phase, label, model, state, duration_ms, tokens, tool_calls
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                f"{run_id}-a{idx}",
                run_id,
                sid,
                phase,
                label,
                phase,
                label,
                model,
                state,
                dur_ms,
                toks,
                calls,
            ),
        )

    # 13. Final assistant summary message.
    m_done = f"{sid}-done"
    add_msg(
        m_done,
        "assistant",
        m_wf,
        172,
        "assistant",
        f"Completed audit for `{sid}` in `{project}` with `Edit`, `Bash`, `exec`, `Read`, `Grep`, subagent, and workflow records.",
        "text",
        in_tok=1120,
        out_tok=140,
        turn_ms=980,
    )

    # Compaction summary row.
    conn.execute(
        """
        INSERT INTO summaries (
          id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            f"{sid}-sum-1",
            sid,
            iso(started, seconds=180),
            "compaction",
            f"Compacted summary for {sid} ({project}): verified markdown, tool cards, subagent drill-in, and multi-phase workflow rendering.",
            "visible",
            4200,
            260,
        ),
    )

    conn.executemany(
        """
        INSERT INTO messages (
          uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
          is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
          cwd, skill, turn_duration_ms, source, harness_kind
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        msg_rows,
    )
    conn.executemany(
        """
        INSERT INTO tool_calls (
          id, message_uuid, session_id, name, presentation, input_json, file_path
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
        tc_rows,
    )
    conn.executemany(
        """
        INSERT INTO tool_results (
          tool_use_id, message_uuid, session_id, content, file_path, is_error
        ) VALUES (?, ?, ?, ?, ?, ?)
        """,
        tr_rows,
    )
    return len(msg_rows)


def seed_memories(conn: sqlite3.Connection, base: dt.datetime) -> None:
    rows = []
    for i in range(10):
        archived = i >= 8
        sid = f"s{1199 - i}"
        project = PROJECTS[i % len(PROJECTS)]
        created = iso(base, minutes=1200 * 35 + i * 17)
        deleted_at = iso(base, minutes=1200 * 35 + i * 17 + 120) if archived else None
        deleted_reason = "superseded by newer benchmark profile" if archived else None
        rows.append(
            (
                f"mem-{i}",
                sid,
                project,
                f"{sid}-u1",
                f"{sid}-done",
                f"notes/{project}/memory-{i}.md",
                json.dumps([f"anchor-{i}", "viewer"]),
                f"Benchmark memory {i} for {project}: keep WAL reads non-blocking and cache timeline heights.",
                created,
                deleted_at,
                deleted_reason,
            )
        )
    conn.executemany(
        """
        INSERT INTO memories (
          id, session_id, project, message_start, message_end,
          path, anchors, summary, created_at, deleted_at, deleted_reason
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        rows,
    )


def seed(db_path: Path) -> None:
    schema_path = Path(__file__).resolve().parents[3] / "packages/core/src/schema.sql"
    schema = schema_path.read_text(encoding="utf-8")

    db_path.parent.mkdir(parents=True, exist_ok=True)
    remove_existing(db_path)

    conn = sqlite3.connect(str(db_path))
    try:
        conn.execute("PRAGMA journal_mode = WAL;")
        conn.executescript(schema)

        base = dt.datetime(2026, 5, 1, 8, 0, 0, tzinfo=dt.timezone.utc)
        conn.execute("BEGIN")

        for i in range(TITLED_COUNT):
            sid = f"s{i}"
            source = SOURCES[i % len(SOURCES)]
            project = PROJECTS[i % len(PROJECTS)]
            branch = BRANCHES[i % len(BRANCHES)]
            started = base + dt.timedelta(minutes=i * 35)
            ended = started + dt.timedelta(minutes=12)
            msg_count = 6 + (i % 9)
            conn.execute(
                """
                INSERT INTO sessions (
                  id, title, project, project_path, started_at, ended_at,
                  git_branch, version, message_count, jsonl_path, source, started_by
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sid,
                    f"Session {i:04d} — {project} parity check",
                    project,
                    f"/Users/bench/src/{project}",
                    iso(started),
                    iso(ended),
                    branch,
                    "1.0.0",
                    msg_count,
                    f"/Users/bench/.{source}/projects/{project}/{sid}.jsonl",
                    source,
                    "user",
                ),
            )
            if i >= RICH_START:
                actual_count = seed_rich_session(conn, i, sid, source, project, started)
                conn.execute(
                    "UPDATE sessions SET message_count = ? WHERE id = ?",
                    (actual_count, sid),
                )

        for i in range(QUIET_COUNT):
            sid = f"q{i}"
            source = SOURCES[i % len(SOURCES)]
            project = PROJECTS[i % len(PROJECTS)]
            started = base + dt.timedelta(minutes=i * 20)
            ended = started + dt.timedelta(minutes=3)
            conn.execute(
                """
                INSERT INTO sessions (
                  id, title, project, project_path, started_at, ended_at,
                  git_branch, version, message_count, jsonl_path, source, started_by
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sid,
                    None,
                    project,
                    f"/Users/bench/src/{project}",
                    iso(started),
                    iso(ended),
                    "main",
                    "1.0.0",
                    1,
                    f"/Users/bench/.{source}/projects/{project}/{sid}.jsonl",
                    source,
                    "system",
                ),
            )

        seed_memories(conn, base)
        conn.commit()
    finally:
        conn.close()


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"usage: {argv[0]} OUTPUT_DB_PATH", file=sys.stderr)
        return 2
    seed(Path(argv[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
