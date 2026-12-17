// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::fs;
use std::path::{Path, PathBuf};

use rusqlite::{Connection, params};

use crate::StoreResult;

pub const CORE_SCHEMA_SQL: &str = include_str!("../../../../../packages/core/src/schema.sql");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FixtureSchemaMode {
    /// Exact 11-column `memories` table from `packages/core/src/schema.sql` (markdown read from `path`).
    StockCoreSchema,
    /// Stock `schema.sql` + additive Stage 1/3 sync-ready `body` and `updated_at` columns on `memories`.
    SyncReadyExtended,
}

#[derive(Debug, Clone)]
pub struct SeededFixture {
    pub home_dir: PathBuf,
    pub obelisk_dir: PathBuf,
    pub db_path: PathBuf,
    pub local_memory_md_path: PathBuf,
    pub fallback_memory_md_path: PathBuf,
}

/// Seeds a deterministic, multi-provider (`claude`, `codex`, `pi`, `kimi`, plus quiet untitled)
/// WAL SQLite database inside `root_dir/.obelisk/obelisk.sqlite`.
pub fn seed_fixture_db(root_dir: &Path, mode: FixtureSchemaMode) -> StoreResult<SeededFixture> {
    let home_dir = root_dir.to_path_buf();
    let obelisk_dir = home_dir.join(".obelisk");
    let memories_dir = obelisk_dir.join("memories");
    fs::create_dir_all(&memories_dir)?;

    let local_memory_md_path = memories_dir.join("2026-11-26-adr0007-seam.md");
    fs::write(
        &local_memory_md_path,
        "# Canonical Transcript Seam\n\n\
         Session detail assembly (`assembleSessionDetail`) never branches on `source` \
         and never parses raw transcript text for provider heuristics.\n",
    )?;

    let fallback_memory_md_path = memories_dir.join("2026-11-25-fts5-quoting.md");
    fs::write(
        &fallback_memory_md_path,
        "# FTS5 Safe Quoting Fallback\n\n\
         Hyphenated identifiers like `sqlite-probe` fall back to quoted token matching.\n",
    )?;

    let db_path = obelisk_dir.join("obelisk.sqlite");
    let conn = Connection::open(&db_path)?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA busy_timeout = 250;",
    )?;
    conn.execute_batch(CORE_SCHEMA_SQL)?;

    if mode == FixtureSchemaMode::SyncReadyExtended {
        conn.execute_batch(
            "ALTER TABLE memories ADD COLUMN body TEXT;
             ALTER TABLE memories ADD COLUMN updated_at TEXT;",
        )?;
    }

    let tx = conn.unchecked_transaction()?;

    // 1. SESSIONS (`claude`, `codex`, `pi`, `kimi` + `quiet-untitled-001`)
    {
        let mut ins_ses = tx.prepare(
            "INSERT INTO sessions
             (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source, started_by)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
        )?;
        // Tie at 2026-11-26T10:05:00.000Z: 'd251...' sorts before 'codex:019e...' under (COALESCE(ended_at, started_at) DESC, id DESC)
        ins_ses.execute(params![
            "d2510000-0000-4000-8000-000000000001",
            "Tune read-only WAL mmap and verify FTS5 triggers",
            "-Users-dev-obelisk",
            "/Users/dev/obelisk",
            "2026-11-26T10:00:00.000Z",
            "2026-11-26T10:05:00.000Z",
            "rune",
            "2.1.304",
            7i64,
            "/Users/dev/.claude/projects/-Users-dev-obelisk/d2510000-0000-4000-8000-000000000001.jsonl",
            "claude",
            Option::<&str>::None,
        ])?;
        ins_ses.execute(params![
            "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
            "Patch Cargo.toml with bundled rusqlite",
            "-Users-dev-obelisk",
            "/Users/dev/obelisk",
            "2026-11-26T10:01:00.000Z",
            "2026-11-26T10:05:00.000Z",
            "rune",
            "0.42.0",
            3i64,
            "/Users/dev/.codex/sessions/2026/11/26/rollout-019e8951.jsonl",
            "codex",
            Option::<&str>::None,
        ])?;
        // ended_at IS NULL -> tests COALESCE(ended_at, started_at)
        ins_ses.execute(params![
            "pi:7f3a9c12:tool-probe",
            "Benchmark virtualized timeline scroll stability",
            "-Users-dev-rune-bench",
            "/Users/dev/rune-bench",
            "2026-11-25T14:20:00.000Z",
            Option::<&str>::None,
            "main",
            "0.83.0",
            3i64,
            "/Users/dev/.pi/agent/sessions/rune-bench/tool-probe.jsonl",
            "pi",
            Option::<&str>::None,
        ])?;
        ins_ses.execute(params![
            "kimi:session-native-1",
            "Explore multi-agent wire protocol manifest",
            "-Users-dev-kimi-lab",
            "/Users/dev/kimi-lab",
            "2026-11-24T09:00:00.000Z",
            "2026-11-24T09:12:00.000Z",
            "feat/wire-v15",
            "1.5",
            4i64,
            "/Users/dev/.kimi/sessions/ws-1/session-native-1/agents/main/wire.jsonl",
            "kimi",
            Option::<&str>::None,
        ])?;
        // Quiet untitled session -> hidden by default catalogue, shown when include_quiet = true
        ins_ses.execute(params![
            "quiet-untitled-001",
            Option::<&str>::None,
            "-Users-dev-obelisk",
            "/Users/dev/obelisk",
            "2026-11-23T08:00:00.000Z",
            "2026-11-23T08:00:05.000Z",
            "main",
            "2.1.304",
            1i64,
            "/Users/dev/.claude/projects/-Users-dev-obelisk/quiet-untitled-001.jsonl",
            "claude",
            Option::<&str>::None,
        ])?;
    }

    // 2. MESSAGES (harness-conformant: is_meta=1 always carries harness_kind)
    {
        let mut ins_msg = tx.prepare(
            "INSERT INTO messages
             (uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
              is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
              cwd, skill, turn_duration_ms, source, harness_kind)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20)",
        )?;

        // === Session 1: Claude ===
        let s_claude = "d2510000-0000-4000-8000-000000000001";
        ins_msg.execute(params![
            "c1-u1",
            s_claude,
            "user",
            Option::<&str>::None,
            "2026-11-26T10:00:00.000Z",
            "user",
            "Configure read-only WAL pragmas (mmap_size = 268435456) and diagnose SQLITE_BUSY_SNAPSHOT.",
            "text",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        // Meta reminder: visible in timeline metadata, excluded from default FTS search
        ins_msg.execute(params![
            "c1-rem1",
            s_claude,
            "user",
            Some("c1-u1"),
            "2026-11-26T10:00:01.000Z",
            "user",
            "<system-reminder>meta_only_reminder_token: obey ADR-0006 and ADR-0007.</system-reminder>",
            "text",
            1,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Some("reminder"),
        ])?;
        // Consecutive thinking -> assistant text + merged tool_use turns (Edit, Bash, Agent)
        ins_msg.execute(params![
            "c1-think1",
            s_claude,
            "assistant",
            Some("c1-rem1"),
            "2026-11-26T10:00:02.000Z",
            "assistant",
            "Checking packages/core/src/db.ts and schema.sql before proposing changes.",
            "thinking",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-a1",
            s_claude,
            "assistant",
            Some("c1-think1"),
            "2026-11-26T10:00:03.000Z",
            "assistant",
            "I inspected the SQLite connection setup and updated the reader pragmas.",
            "text",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            1840i64,
            320i64,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            2450i64,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tu-edit",
            s_claude,
            "assistant",
            Some("c1-a1"),
            "2026-11-26T10:00:04.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tr-edit",
            s_claude,
            "user",
            Some("c1-tu-edit"),
            "2026-11-26T10:00:05.000Z",
            "user",
            "",
            "tool_result",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tu-bash",
            s_claude,
            "assistant",
            Some("c1-tr-edit"),
            "2026-11-26T10:00:06.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tr-bash",
            s_claude,
            "user",
            Some("c1-tu-bash"),
            "2026-11-26T10:00:07.000Z",
            "user",
            "",
            "tool_result",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tu-agent",
            s_claude,
            "assistant",
            Some("c1-tr-bash"),
            "2026-11-26T10:00:08.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tr-agent",
            s_claude,
            "user",
            Some("c1-tu-agent"),
            "2026-11-26T10:00:09.000Z",
            "user",
            "",
            "tool_result",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        // Subagent sidechain messages (must NOT appear in main timeline; loaded via load_subagent_detail)
        ins_msg.execute(params![
            "c1-sub-u1",
            s_claude,
            "user",
            Option::<&str>::None,
            "2026-11-26T10:00:08.200Z",
            "user",
            "Audit FTS5 triggers on messages_fts and memories_fts.",
            "text",
            1,
            "visible",
            Option::<&str>::None,
            1,
            Some("c1-subagent-reviewer"),
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Some("task"),
        ])?;
        ins_msg.execute(params![
            "c1-sub-a1",
            s_claude,
            "assistant",
            Some("c1-sub-u1"),
            "2026-11-26T10:00:08.800Z",
            "assistant",
            "Verified messages_fts_ai, messages_fts_au, and messages_fts_ad triggers.",
            "text",
            0,
            "visible",
            Some("claude-sonnet-4-6"),
            1,
            Some("c1-subagent-reviewer"),
            620i64,
            320i64,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            600i64,
            "claude",
            Option::<&str>::None,
        ])?;
        // Follow-up user prompt starting a second turn with standalone Skill + Workflow
        ins_msg.execute(params![
            "c1-u2",
            s_claude,
            "user",
            Some("c1-tr-agent"),
            "2026-11-26T10:00:30.000Z",
            "user",
            "Run the adapter-review skill and execute the adapter-audit workflow.",
            "text",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        // Standalone Skill invocation + skill_instructions (skill_md)
        ins_msg.execute(params![
            "c1-tu-skill",
            s_claude,
            "assistant",
            Some("c1-u2"),
            "2026-11-26T10:01:00.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Some("adapter-review"),
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-skill-md",
            s_claude,
            "user",
            Some("c1-tu-skill"),
            "2026-11-26T10:01:01.000Z",
            "user",
            "# Adapter Review Skill\nVerify SQLite round-trip equivalence under assembleSessionDetail.",
            "skill_instructions",
            1,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Some("adapter-review"),
            Option::<i64>::None,
            "claude",
            Some("skill"),
        ])?;
        // Workflow tool call
        ins_msg.execute(params![
            "c1-tu-wf",
            s_claude,
            "assistant",
            Some("c1-skill-md"),
            "2026-11-26T10:02:00.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("claude-opus-4-6"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "c1-tr-wf",
            s_claude,
            "user",
            Some("c1-tu-wf"),
            "2026-11-26T10:05:00.000Z",
            "user",
            "",
            "tool_result",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Option::<&str>::None,
        ])?;

        // === Session 2: Codex ===
        let s_codex = "codex:019e8951-3e7d-7343-a3e3-05bff48a317d";
        // Hidden context envelope -> MUST be omitted from timeline and FTS search!
        ins_msg.execute(params![
            "cx-hidden-env",
            s_codex,
            "user",
            Option::<&str>::None,
            "2026-11-26T10:01:00.000Z",
            "user",
            "<environment_context>hidden_secret_envelope_token</environment_context>",
            "text",
            1,
            "hidden",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "codex",
            Some("other"),
        ])?;
        ins_msg.execute(params![
            "cx-u1",
            s_codex,
            "user",
            Option::<&str>::None,
            "2026-11-26T10:02:00.000Z",
            "user",
            "Add rusqlite bundled feature to native/rune/Cargo.toml with apply_patch.",
            "text",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "codex",
            Option::<&str>::None,
        ])?;
        // Assistant response + same-timestamp `:think` child (`cx-a1` sorts before `cx-a1:think:0`!)
        ins_msg.execute(params![
            "cx-a1",
            s_codex,
            "assistant",
            Some("cx-u1"),
            "2026-11-26T10:03:00.000Z",
            "assistant",
            "Applied the utf-8 Cargo.toml dependency patch for sqlite-probe and ran cargo check.",
            "text",
            0,
            "visible",
            Some("gpt-5-codex"),
            0,
            Option::<&str>::None,
            950i64,
            180i64,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            1120i64,
            "codex",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "cx-a1:think:0",
            s_codex,
            "assistant",
            Some("cx-a1"),
            "2026-11-26T10:03:00.000Z",
            "assistant",
            "Bundled SQLite compiles FTS5 deterministically without system version drift.",
            "thinking",
            0,
            "visible",
            Some("gpt-5-codex"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "codex",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "cx-tu-patch",
            s_codex,
            "assistant",
            Some("cx-a1"),
            "2026-11-26T10:04:00.000Z",
            "assistant",
            "",
            "tool_use",
            0,
            "visible",
            Some("gpt-5-codex"),
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "codex",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "cx-tr-patch",
            s_codex,
            "user",
            Some("cx-tu-patch"),
            "2026-11-26T10:05:00.000Z",
            "user",
            "",
            "tool_result",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "codex",
            Option::<&str>::None,
        ])?;

        // === Session 3: Pi (includes inactive superseded branch message!) ===
        let s_pi = "pi:7f3a9c12:tool-probe";
        ins_msg.execute(params![
            "pi-u1",
            s_pi,
            "user",
            Option::<&str>::None,
            "2026-11-25T14:20:01.000Z",
            "user",
            "Measure virtualized list scroll anchor stability on 10,000 rows.",
            "text",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/rune-bench",
            Option::<&str>::None,
            Option::<i64>::None,
            "pi",
            Option::<&str>::None,
        ])?;
        // Inactive superseded branch turn -> omitted from detail & default FTS, kept in usage tokens
        ins_msg.execute(params![
            "pi-abandoned-branch",
            s_pi,
            "assistant",
            Some("pi-u1"),
            "2026-11-25T14:20:05.000Z",
            "assistant",
            "superseded_branch_token_omega abandoned layout experiment",
            "text",
            0,
            "inactive",
            Some("probe-model"),
            0,
            Option::<&str>::None,
            500i64,
            120i64,
            "/Users/dev/rune-bench",
            Option::<&str>::None,
            Option::<i64>::None,
            "pi",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "pi-a1",
            s_pi,
            "assistant",
            Some("pi-u1"),
            "2026-11-25T14:21:00.000Z",
            "assistant",
            "Reader anchor drift remained 0.0px across forward and backward virtual scroll.",
            "text",
            0,
            "visible",
            Some("probe-model"),
            0,
            Option::<&str>::None,
            410i64,
            95i64,
            "/Users/dev/rune-bench",
            Option::<&str>::None,
            780i64,
            "pi",
            Option::<&str>::None,
        ])?;

        // === Session 4: Kimi ===
        let s_kimi = "kimi:session-native-1";
        ins_msg.execute(params![
            "kimi-u1",
            s_kimi,
            "user",
            Option::<&str>::None,
            "2026-11-24T09:00:01.000Z",
            "user",
            "Inspect wire.jsonl manifest v1.5 and subagent explore profile.",
            "text",
            0,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/kimi-lab",
            Option::<&str>::None,
            Option::<i64>::None,
            "kimi",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "kimi-a1",
            s_kimi,
            "assistant",
            Some("kimi-u1"),
            "2026-11-24T09:12:00.000Z",
            "assistant",
            "Kimi wire manifest parsed cleanly with explore subagent agent-7.",
            "text",
            0,
            "visible",
            Some("kimi-k2"),
            0,
            Option::<&str>::None,
            310i64,
            88i64,
            "/Users/dev/kimi-lab",
            Option::<&str>::None,
            920i64,
            "kimi",
            Option::<&str>::None,
        ])?;
        ins_msg.execute(params![
            "kimi-sub-u1",
            s_kimi,
            "user",
            Option::<&str>::None,
            "2026-11-24T09:05:00.000Z",
            "user",
            "Explore agents/agent-7 directory layout",
            "text",
            1,
            "visible",
            Option::<&str>::None,
            1,
            Some("kimi:session-native-1:agent-7"),
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/kimi-lab",
            Option::<&str>::None,
            Option::<i64>::None,
            "kimi",
            Some("task"),
        ])?;

        // === Session 5: Quiet untitled ===
        ins_msg.execute(params![
            "quiet-u1",
            "quiet-untitled-001",
            "user",
            Option::<&str>::None,
            "2026-11-23T08:00:00.000Z",
            "user",
            "warmup ping",
            "text",
            1,
            "visible",
            Option::<&str>::None,
            0,
            Option::<&str>::None,
            Option::<i64>::None,
            Option::<i64>::None,
            "/Users/dev/obelisk",
            Option::<&str>::None,
            Option::<i64>::None,
            "claude",
            Some("command"),
        ])?;
    }

    // 3. TOOL CALLS & TOOL RESULTS (diffs, terminal errors, skill, agent, workflow, apply_patch)
    {
        let mut ins_tc = tx.prepare(
            "INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        )?;
        let mut ins_tr = tx.prepare(
            "INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, file_path, is_error)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        )?;

        let s_claude = "d2510000-0000-4000-8000-000000000001";
        // Edit with old_string / new_string diff
        ins_tc.execute(params![
            "c1-call-edit",
            "c1-tu-edit",
            s_claude,
            "Edit",
            "default",
            r#"{"file_path":"/Users/dev/obelisk/packages/core/src/db.ts","old_string":"const db = new DatabaseSync(DB_PATH, { readOnly: true });\ndb.exec('PRAGMA busy_timeout=250');","new_string":"const db = new DatabaseSync(DB_PATH, { readOnly: true });\ndb.exec('PRAGMA busy_timeout=250; PRAGMA query_only=ON; PRAGMA mmap_size=268435456;');"}"#,
            Some("/Users/dev/obelisk/packages/core/src/db.ts"),
        ])?;
        ins_tr.execute(params![
            "c1-call-edit",
            "c1-tr-edit",
            s_claude,
            "Updated /Users/dev/obelisk/packages/core/src/db.ts (+1 -1)",
            Some("/Users/dev/obelisk/packages/core/src/db.ts"),
            0,
        ])?;

        // Bash failure (is_error = 1 AND 'Exit code 1...')
        ins_tc.execute(params![
            "c1-call-bash",
            "c1-tu-bash",
            s_claude,
            "Bash",
            "default",
            r#"{"command":"npm test","description":"Run repository contract suite"}"#,
            Option::<&str>::None,
        ])?;
        ins_tr.execute(params![
            "c1-call-bash",
            "c1-tr-bash",
            s_claude,
            "Exit code 1\nFAIL tests/indexer-readonly.test.mjs\nError: SQLITE_BUSY_SNAPSHOT during stale read transaction",
            Option::<&str>::None,
            1,
        ])?;

        // Agent subagent spawn
        ins_tc.execute(params![
            "c1-call-agent",
            "c1-tu-agent",
            s_claude,
            "Agent",
            "default",
            r#"{"description":"Verify FTS5 triggers","subagent_type":"reviewer"}"#,
            Option::<&str>::None,
        ])?;
        ins_tr.execute(params![
            "c1-call-agent",
            "c1-tr-agent",
            s_claude,
            "All FTS5 triggers verified.",
            Option::<&str>::None,
            0,
        ])?;

        // Skill presentation = 'skill'
        ins_tc.execute(params![
            "c1-call-skill",
            "c1-tu-skill",
            s_claude,
            "Skill",
            "skill",
            r#"{"skill":"adapter-review"}"#,
            Option::<&str>::None,
        ])?;

        // Workflow spawn
        ins_tc.execute(params![
            "c1-call-wf",
            "c1-tu-wf",
            s_claude,
            "Workflow",
            "default",
            r#"{"workflow":"adapter-audit"}"#,
            Option::<&str>::None,
        ])?;
        ins_tr.execute(params![
            "c1-call-wf",
            "c1-tr-wf",
            s_claude,
            "Run ID: run-review-1\nSummary: 2 agents completed",
            Option::<&str>::None,
            0,
        ])?;

        // Codex apply_patch unified diff
        let s_codex = "codex:019e8951-3e7d-7343-a3e3-05bff48a317d";
        ins_tc.execute(params![
            "cx-call-patch",
            "cx-tu-patch",
            s_codex,
            "apply_patch",
            "default",
            "{\"input\":\"*** Begin Patch\\n*** Update File: native/rune/Cargo.toml\\n@@\\n [dependencies]\\n-rusqlite = \\\"0.44\\\"\\n+rusqlite = { version = \\\"0.44\\\", features = [\\\"bundled\\\", \\\"functions\\\"] }\\n*** End Patch\\n\"}",
            Some("native/rune/Cargo.toml"),
        ])?;
        ins_tr.execute(params![
            "cx-call-patch",
            "cx-tr-patch",
            s_codex,
            "Success. Updated the following files:\nM native/rune/Cargo.toml\n",
            Some("native/rune/Cargo.toml"),
            0,
        ])?;
    }

    // 4. SUBAGENTS, WORKFLOWS, WORKFLOW_AGENTS, SUMMARIES
    tx.execute(
        "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            "c1-subagent-reviewer",
            "d2510000-0000-4000-8000-000000000001",
            "c1-call-agent",
            "reviewer",
            "Verify FTS5 triggers",
            600i64,
            940i64,
        ],
    )?;
    tx.execute(
        "INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        params![
            "kimi:session-native-1:agent-7",
            "kimi:session-native-1",
            Option::<&str>::None,
            "explore",
            "Explore wire manifest",
            410i64,
            220i64,
        ],
    )?;
    tx.execute(
        "INSERT INTO workflows (run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp, agent_count, duration_ms, total_tokens, status, workflow_name)
         VALUES (?1, ?2, ?3, 'task-1', NULL, '{\"ok\":true}', '2026-11-26T10:02:00.000Z', 2, 3000, 2100, 'complete', 'adapter-audit')",
        params!["run-review-1", "d2510000-0000-4000-8000-000000000001", "c1-call-wf"],
    )?;
    tx.execute(
        "INSERT INTO workflow_agents (agent_id, run_id, session_id, agent_type, description, phase, label, model, state, duration_ms, tokens, tool_calls)
         VALUES ('wf-agent-1', 'run-review-1', 'd2510000-0000-4000-8000-000000000001', 'auditor', 'Check schema', 'audit', 'Schema Auditor', 'claude-sonnet-4-6', 'complete', 1400, 1050, 3)",
        [],
    )?;
    tx.execute(
        "INSERT INTO workflow_agents (agent_id, run_id, session_id, agent_type, description, phase, label, model, state, duration_ms, tokens, tool_calls)
         VALUES ('wf-agent-2', 'run-review-1', 'd2510000-0000-4000-8000-000000000001', 'verifier', 'Check FTS', 'verify', 'FTS Verifier', 'claude-sonnet-4-6', 'complete', 1600, 1050, 2)",
        [],
    )?;

    tx.execute(
        "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
         VALUES ('c1-sum-1', 'd2510000-0000-4000-8000-000000000001', '2026-11-26T10:05:00.000Z', 'claude:away_summary', 'Configured read-only WAL mmap and verified FTS5 triggers.', 'visible', NULL, NULL)",
        [],
    )?;
    tx.execute(
        "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
         VALUES ('pi-sum-inactive', 'pi:7f3a9c12:tool-probe', '2026-11-25T14:20:10.000Z', 'pi:branch_summary', 'Superseded branch summary', 'inactive', 110, 45)",
        [],
    )?;
    tx.execute(
        "INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens)
         VALUES ('pi-sum-visible', 'pi:7f3a9c12:tool-probe', '2026-11-25T14:20:30.000Z', 'pi:compaction', 'Compacted Pi scroll benchmark setup', 'visible', 210, 60)",
        [],
    )?;

    // 5. MEMORIES (Stock 11-column vs Extended 13-column Sync-Ready)
    let local_md_str = local_memory_md_path.to_string_lossy().into_owned();
    let fallback_md_str = fallback_memory_md_path.to_string_lossy().into_owned();
    match mode {
        FixtureSchemaMode::StockCoreSchema => {
            let mut ins_mem = tx.prepare(
                "INSERT INTO memories
                 (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            )?;
            ins_mem.execute(params![
                "mem-stock-001",
                "d2510000-0000-4000-8000-000000000001",
                "-Users-dev-obelisk",
                "c1-u1",
                "c1-a1",
                &local_md_str,
                r#"[{"path":"packages/core/src/session-detail.ts","line":658}]"#,
                "Canonical transcript seam forbids provider branching in session detail",
                "2026-11-26T10:10:00.000Z",
                Option::<&str>::None,
                Option::<&str>::None,
            ])?;
            ins_mem.execute(params![
                "mem-stock-archived-002",
                "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
                "-Users-dev-obelisk",
                "cx-u1",
                "cx-a1",
                &fallback_md_str,
                Option::<&str>::None,
                "Archived draft memory before WAL tuning",
                "2026-11-24T08:00:00.000Z",
                Some("2026-11-25T09:00:00.000Z"),
                Some("Superseded by Stage 1 WAL contract"),
            ])?;
        }
        FixtureSchemaMode::SyncReadyExtended => {
            let mut ins_mem = tx.prepare(
                "INSERT INTO memories
                 (id, session_id, project, message_start, message_end, path, anchors, summary, created_at, deleted_at, deleted_reason, body, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
            )?;
            // 1. Remote-synced memory: local `path` does NOT exist on this machine, inline `body` renders offline!
            ins_mem.execute(params![
                "mem-sync-inline-001",
                "d2510000-0000-4000-8000-000000000001",
                "-Users-dev-obelisk",
                "c1-u1",
                "c1-a1",
                "/Users/remote-macbook/work/obelisk/.obelisk/memories/wal-mmap.md",
                r#"[{"path":"packages/core/src/db.ts","line":52}]"#,
                "Read-only WAL mmap keeps pages in OS clean file cache with zero dirty RSS",
                "2026-11-26T10:10:00.000Z",
                Option::<&str>::None,
                Option::<&str>::None,
                Some("# Read-Only WAL mmap Tuning\n\nUse `PRAGMA mmap_size = 268435456;` and `sqlite3_db_release_memory` so clean pages live in the kernel page cache rather than anonymous RSS.\n"),
                Some("2026-11-26T12:30:00.000Z"),
            ])?;
            // 2. Pre-backfill memory in extended DB (`body = NULL`, falls back to local `path` file!)
            ins_mem.execute(params![
                "mem-sync-fallback-002",
                "codex:019e8951-3e7d-7343-a3e3-05bff48a317d",
                "-Users-dev-obelisk",
                "cx-u1",
                "cx-a1",
                &fallback_md_str,
                Option::<&str>::None,
                "FTS5 safe quoting fallback for hyphenated code tokens",
                "2026-11-25T15:00:00.000Z",
                Option::<&str>::None,
                Option::<&str>::None,
                Option::<&str>::None,
                Option::<&str>::None,
            ])?;
            // 3. Tombstoned synced memory (`deleted_at` set)
            ins_mem.execute(params![
                "mem-sync-tombstone-003",
                "pi:7f3a9c12:tool-probe",
                "-Users-dev-rune-bench",
                "pi-u1",
                "pi-a1",
                "/Users/remote-macbook/work/rune-bench/.obelisk/memories/old.md",
                Option::<&str>::None,
                "Revoked conclusion from superseded branch",
                "2026-11-24T08:00:00.000Z",
                Some("2026-11-26T13:00:00.000Z"),
                Some("Revoked via attune forget()"),
                Some("# Revoked\nDo not use."),
                Some("2026-11-26T13:00:00.000Z"),
            ])?;
        }
    }

    // 6. INDEX_STATE BUILD MARKERS & TRACKED UNITS (no __app_heartbeat__ written by viewer!)
    tx.execute(
        "INSERT INTO index_state (jsonl_path, mtime, lines_processed, replay_required, cursor)
         VALUES ('__last_build__', 1764151500000.0, 0, 0, NULL),
                ('__app_last_successful_build__', 1764151500000.0, 0, 0, NULL),
                ('/Users/dev/.claude/projects/-Users-dev-obelisk/d2510000-0000-4000-8000-000000000001.jsonl', 1764151500000.0, 14, 0, NULL),
                ('/Users/dev/.codex/sessions/2026/11/26/rollout-019e8951.jsonl', 1764151500000.0, 6, 0, NULL)",
        [],
    )?;

    tx.commit()?;
    drop(conn);

    Ok(SeededFixture {
        home_dir,
        obelisk_dir,
        db_path,
        local_memory_md_path,
        fallback_memory_md_path,
    })
}
