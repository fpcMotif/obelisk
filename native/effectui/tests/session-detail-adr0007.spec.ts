// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { describe, expect, test } from "bun:test"
import * as Schema from "effect/Schema"
import type {
  MessageRow,
  SessionRowsResult,
  SessionSummary,
  SubagentRow,
  SubagentRowsResult,
  SummaryRow,
  ToolCallRow,
  ToolResultRow,
  WorkflowAgentRow,
  WorkflowRow
} from "../src/app/schemas.js"
import {
  assembleSessionDetail,
  assembleSubagentDetail,
  computeOldNewDiff,
  parseUnifiedPatch
} from "../src/app/session-detail.js"
import {
  AssembledSessionDetailSchema,
  AssembledSubagentDetailSchema
} from "../src/app/session-detail-types.js"

const decodeSessionDetail = Schema.decodeUnknownSync(AssembledSessionDetailSchema)
const decodeSubagentDetail = Schema.decodeUnknownSync(AssembledSubagentDetailSchema)

function makeSession(overrides: Partial<SessionSummary> = {}): SessionSummary {
  return {
    id: "sess-1",
    title: "Test Session",
    project: "obelisk",
    project_path: "/workspace/obelisk",
    started_at: "2026-06-10T10:00:00Z",
    ended_at: "2026-06-10T10:05:00Z",
    git_branch: "main",
    version: "1.0.0",
    message_count: 4,
    jsonl_path: "/workspace/obelisk/sess-1.jsonl",
    source: "claude",
    fts_snippet: null,
    ...overrides
  }
}

function makeMessage(overrides: Partial<MessageRow> & { uuid: string }): MessageRow {
  return {
    session_id: "sess-1",
    type: "user",
    parent_uuid: null,
    timestamp: "2026-06-10T10:00:00Z",
    role: "user",
    text: "",
    content_type: "text",
    is_meta: 0,
    visibility: "visible",
    model: null,
    is_sidechain: 0,
    agent_id: null,
    input_tokens: null,
    output_tokens: null,
    cwd: "/workspace/obelisk",
    skill: null,
    turn_duration_ms: null,
    source: "claude",
    harness_kind: null,
    ...overrides
  }
}

function makeToolCall(overrides: Partial<ToolCallRow> & { id: string }): ToolCallRow {
  return {
    message_uuid: "msg-1",
    session_id: "sess-1",
    name: "Read",
    presentation: "default",
    input_json: "{}",
    file_path: null,
    ...overrides
  }
}

function makeToolResult(
  overrides: Partial<ToolResultRow> & { tool_use_id: string }
): ToolResultRow {
  return {
    message_uuid: "res-1",
    session_id: "sess-1",
    content: "",
    file_path: null,
    is_error: 0,
    ...overrides
  }
}

function makeSubagent(overrides: Partial<SubagentRow> & { agent_id: string }): SubagentRow {
  return {
    session_id: "sess-1",
    parent_tool_use_id: null,
    agent_type: "general-purpose",
    description: "Inspect repository",
    duration_ms: 1200,
    total_tokens: 450,
    ...overrides
  }
}

function makeWorkflow(overrides: Partial<WorkflowRow> & { run_id: string }): WorkflowRow {
  return {
    session_id: "sess-1",
    parent_tool_use_id: null,
    task_id: null,
    script: null,
    result_json: null,
    timestamp: "2026-06-10T10:01:00Z",
    agent_count: null,
    duration_ms: 3400,
    total_tokens: 1800,
    status: "complete",
    workflow_name: "review",
    ...overrides
  }
}

function makeWorkflowAgent(
  overrides: Partial<WorkflowAgentRow> & { agent_id: string }
): WorkflowAgentRow {
  return {
    run_id: "run-1",
    session_id: "sess-1",
    agent_type: null,
    description: null,
    phase: null,
    label: null,
    model: null,
    state: null,
    duration_ms: null,
    tokens: null,
    tool_calls: null,
    ...overrides
  }
}

function makeSummary(overrides: Partial<SummaryRow> & { id: string }): SummaryRow {
  return {
    session_id: "sess-1",
    timestamp: "2026-06-10T10:04:00Z",
    source: "pi:branch_summary",
    content: "Summary body",
    visibility: "visible",
    input_tokens: 100,
    output_tokens: 25,
    ...overrides
  }
}

function makeSessionRows(overrides: Partial<SessionRowsResult> = {}): SessionRowsResult {
  const messages = overrides.messages ?? []
  return {
    session: makeSession(),
    messages,
    tool_calls: [],
    tool_results: [],
    subagents: [],
    workflows: [],
    workflow_agents: [],
    summaries: [],
    total_visible_messages: messages.length,
    truncated: false,
    ...overrides
  }
}

describe("ADR-0007 canonical session and subagent detail assembly", () => {
  test("normalizes visibility so only visible messages and visible summaries enter assembled detail", () => {
    const rows = makeSessionRows({
      messages: [
        makeMessage({ uuid: "m-null", timestamp: "2026-06-10T10:00:01Z", visibility: null, text: "from-null" }),
        makeMessage({ uuid: "m-visible", timestamp: "2026-06-10T10:00:02Z", visibility: "visible", text: "from-visible" }),
        makeMessage({ uuid: "m-inactive", timestamp: "2026-06-10T10:00:03Z", visibility: "inactive", text: "superseded-branch" }),
        makeMessage({ uuid: "m-hidden", timestamp: "2026-06-10T10:00:04Z", visibility: "hidden", text: "transport-envelope" }),
        makeMessage({ uuid: "m-unknown", timestamp: "2026-06-10T10:00:05Z", visibility: "future-unknown", text: "unknown-visibility" })
      ],
      tool_calls: [
        makeToolCall({ id: "tc-hidden", message_uuid: "m-inactive", name: "Bash", input_json: '{"command":"rm -rf"}' })
      ],
      summaries: [
        makeSummary({ id: "s-null", visibility: null, content: "null-vis-summary" }),
        makeSummary({ id: "s-visible", visibility: "visible", content: "visible-summary" }),
        makeSummary({ id: "s-inactive", visibility: "inactive", content: "inactive-summary" }),
        makeSummary({ id: "s-hidden", visibility: "hidden", content: "hidden-summary" }),
        makeSummary({ id: "s-future", visibility: "experimental", content: "future-summary" })
      ],
      total_visible_messages: 2
    })

    const detail = assembleSessionDetail(rows)
    decodeSessionDetail(detail)

    expect(detail.messages.map((m) => m.text)).toEqual(["from-null", "from-visible"])
    expect(detail.summaries.map((s) => s.content)).toEqual(["null-vis-summary", "visible-summary"])
  })

  test("scopes main session timeline to agent_id === null or child-as-session agent_id === session.id, while assembleSubagentDetail scopes to agent_id", () => {
    const childSessionId = "child-agent-session-42"
    const messages: MessageRow[] = [
      makeMessage({
        uuid: "m-root",
        session_id: childSessionId,
        agent_id: null,
        timestamp: "2026-06-10T10:00:01Z",
        text: "root timeline message"
      }),
      makeMessage({
        uuid: "m-child-self",
        session_id: childSessionId,
        agent_id: childSessionId,
        timestamp: "2026-06-10T10:00:02Z",
        type: "assistant",
        role: "assistant",
        text: "child-as-session first-class message"
      }),
      makeMessage({
        uuid: "m-nested-subagent",
        session_id: childSessionId,
        agent_id: "nested-worker-9",
        timestamp: "2026-06-10T10:00:03Z",
        type: "assistant",
        role: "assistant",
        text: "nested subagent message excluded from parent timeline"
      }),
      makeMessage({
        uuid: "m-nested-subagent-inactive",
        session_id: childSessionId,
        agent_id: "nested-worker-9",
        visibility: "inactive",
        timestamp: "2026-06-10T10:00:04Z",
        type: "assistant",
        role: "assistant",
        text: "inactive subagent message"
      })
    ]

    const sessionDetail = assembleSessionDetail(
      makeSessionRows({
        session: makeSession({ id: childSessionId }),
        messages,
        total_visible_messages: 2
      })
    )
    decodeSessionDetail(sessionDetail)
    expect(sessionDetail.messages.map((m) => m.uuid)).toEqual(["m-root", "m-child-self"])

    const subagentInput: SubagentRowsResult = {
      agent_id: "nested-worker-9",
      messages,
      tool_calls: [],
      tool_results: []
    }
    const subagentDetail = assembleSubagentDetail(subagentInput)
    decodeSubagentDetail(subagentDetail)
    expect(subagentDetail.agent_id).toBe("nested-worker-9")
    expect(subagentDetail.messages.map((m) => m.uuid)).toEqual(["m-nested-subagent"])
  })

  test("sorts messages canonically by (timestamp ?? '') ASC with deterministic uuid ASC tie-break", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({ uuid: "msg-c", timestamp: "2026-06-10T10:00:01Z", text: "later" }),
          makeMessage({ uuid: "msg-b", timestamp: "2026-06-10T10:00:00Z", text: "tie-second" }),
          makeMessage({ uuid: "msg-null", timestamp: null, text: "null-timestamp-first" }),
          makeMessage({ uuid: "msg-a", timestamp: "2026-06-10T10:00:00Z", text: "tie-first" })
        ]
      })
    )

    expect(detail.messages.map((m) => m.uuid)).toEqual([
      "msg-null",
      "msg-a",
      "msg-b",
      "msg-c"
    ])
  })

  test("attaches parent-linked :think messages in Pass 1 even when equal timestamps sort parent before parent:think", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "resp-1",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "text",
            text: "Final answer"
          }),
          makeMessage({
            uuid: "resp-1:think:0",
            parent_uuid: "resp-1",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "First reasoning part"
          }),
          makeMessage({
            uuid: "resp-1:think:1",
            parent_uuid: "resp-1",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "Second reasoning part"
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.messages).toHaveLength(1)
    expect(detail.messages[0]?.uuid).toBe("resp-1")
    expect(detail.messages[0]?.text).toBe("Final answer")
    expect(detail.messages[0]?.thinking).toBe("First reasoning part\n\nSecond reasoning part")
  })

  test("folds consecutive sequential thinking rows into following assistant message or emits standalone thinking when none follows", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "t-1",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "Step A"
          }),
          makeMessage({
            uuid: "t-2",
            timestamp: "2026-06-10T10:00:01Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "Step B"
          }),
          makeMessage({
            uuid: "a-1",
            timestamp: "2026-06-10T10:00:02Z",
            type: "assistant",
            role: "assistant",
            content_type: "text",
            text: "Answer after sequential thinking"
          }),
          makeMessage({
            uuid: "t-trailing-1",
            timestamp: "2026-06-10T10:00:03Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "Aborted turn thought 1"
          }),
          makeMessage({
            uuid: "t-trailing-2",
            timestamp: "2026-06-10T10:00:04Z",
            type: "assistant",
            role: "assistant",
            content_type: "thinking",
            text: "Aborted turn thought 2"
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.messages).toHaveLength(2)
    expect(detail.messages[0]?.uuid).toBe("a-1")
    expect(detail.messages[0]?.thinking).toBe("Step A\n\nStep B")
    expect(detail.messages[1]?.uuid).toBe("t-trailing-1")
    expect(detail.messages[1]?.content_type).toBe("thinking")
    expect(detail.messages[1]?.text).toBe("Aborted turn thought 1\n\nAborted turn thought 2")
  })

  test("preserves exact SQLite tc.rowid tool_calls order across single and folded assistant messages", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "m-tools-1",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          }),
          makeMessage({
            uuid: "m-tools-2",
            timestamp: "2026-06-10T10:00:01Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: "Adopted explanation"
          })
        ],
        tool_calls: [
          makeToolCall({ id: "z-first-by-rowid", message_uuid: "m-tools-1", name: "Write", input_json: '{"file_path":"/z.ts"}' }),
          makeToolCall({ id: "a-second-by-rowid", message_uuid: "m-tools-1", name: "Bash", input_json: '{"command":"bun test"}' }),
          makeToolCall({ id: "m-third-by-rowid", message_uuid: "m-tools-2", name: "Read", input_json: '{"path":"/a.ts"}' })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.messages).toHaveLength(1)
    expect(detail.messages[0]?.text).toBe("Adopted explanation")
    expect(detail.messages[0]?.tool_calls.map((tc) => tc.id)).toEqual([
      "z-first-by-rowid",
      "a-second-by-rowid",
      "m-third-by-rowid"
    ])
  })

  test("omits attached tool_result messages and empty orphan tool_results while preserving orphan tool_result messages with text", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "a-text",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "text",
            text: "Running checks"
          }),
          makeMessage({
            uuid: "orphan-empty",
            timestamp: "2026-06-10T10:00:01Z",
            type: "user",
            role: "user",
            content_type: "tool_result",
            text: ""
          }),
          makeMessage({
            uuid: "a-tool",
            timestamp: "2026-06-10T10:00:02Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          }),
          makeMessage({
            uuid: "attached-result-msg",
            timestamp: "2026-06-10T10:00:03Z",
            type: "user",
            role: "user",
            content_type: "tool_result",
            text: "even with mirror text on row, attached result folds into call"
          }),
          makeMessage({
            uuid: "orphan-with-text",
            timestamp: "2026-06-10T10:00:04Z",
            type: "user",
            role: "user",
            content_type: "tool_result",
            text: "Unattached tool output preserved as visible evidence"
          })
        ],
        tool_calls: [
          makeToolCall({
            id: "call-1",
            message_uuid: "a-tool",
            name: "Bash",
            input_json: '{"command":"npm test"}'
          })
        ],
        tool_results: [
          makeToolResult({
            tool_use_id: "call-1",
            message_uuid: "attached-result-msg",
            content: "Exit code 1: test failed",
            is_error: 1
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.messages.map((m) => m.uuid)).toEqual(["a-text", "orphan-with-text"])
    expect(detail.messages[0]?.tool_calls).toHaveLength(1)
    expect(detail.messages[0]?.tool_calls[0]?.result).toEqual({
      tool_use_id: "call-1",
      message_uuid: "attached-result-msg",
      content: "Exit code 1: test failed",
      file_path: null,
      is_error: true
    })
    expect(detail.messages[1]?.text).toBe("Unattached tool output preserved as visible evidence")
  })

  test("uses presentation === 'skill' (never tool name) to keep skill calls standalone and absorb skill_instructions", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "custom-skill-call",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          }),
          makeMessage({
            uuid: "skill-instructions-msg",
            timestamp: "2026-06-10T10:00:01Z",
            type: "user",
            role: "user",
            content_type: "skill_instructions",
            is_meta: 1,
            text: "# Custom Skill Guide\nFollow ADR-0007."
          }),
          makeMessage({
            uuid: "tool-named-skill-but-default",
            timestamp: "2026-06-10T10:00:02Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          }),
          makeMessage({
            uuid: "next-regular-tool",
            timestamp: "2026-06-10T10:00:03Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          })
        ],
        tool_calls: [
          // Named "LoadPlaybook", NOT "Skill", yet presentation === "skill" -> must stay standalone!
          makeToolCall({
            id: "tc-1",
            message_uuid: "custom-skill-call",
            name: "LoadPlaybook",
            presentation: "skill",
            input_json: '{"skill":"adr0007"}'
          }),
          // Named "Skill", yet presentation === "default" -> must fold with next-regular-tool!
          makeToolCall({
            id: "tc-2",
            message_uuid: "tool-named-skill-but-default",
            name: "Skill",
            presentation: "default",
            input_json: '{"name":"not-a-skill-presentation"}'
          }),
          makeToolCall({
            id: "tc-3",
            message_uuid: "next-regular-tool",
            name: "Read",
            presentation: "default",
            input_json: '{"file_path":"/README.md"}'
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.messages).toHaveLength(2)
    expect(detail.messages[0]?.uuid).toBe("custom-skill-call")
    expect(detail.messages[0]?.skill_markdown).toBe("# Custom Skill Guide\nFollow ADR-0007.")
    expect(detail.messages[0]?.tool_calls.map((tc) => tc.id)).toEqual(["tc-1"])

    expect(detail.messages[1]?.uuid).toBe("tool-named-skill-but-default")
    expect(detail.messages[1]?.tool_calls.map((tc) => tc.id)).toEqual(["tc-2", "tc-3"])
  })

  test("deduplicates workflow_agents by agent_id (non-null fields win) and attaches subagents and workflows to tool calls", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "m-dispatch",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use",
            text: ""
          })
        ],
        tool_calls: [
          makeToolCall({
            id: "call-subagent",
            message_uuid: "m-dispatch",
            name: "Agent",
            input_json: '{"description":"Audit ADR-0007"}'
          }),
          makeToolCall({
            id: "call-workflow",
            message_uuid: "m-dispatch",
            name: "Workflow",
            input_json: '{"workflow":"verify"}'
          })
        ],
        subagents: [
          makeSubagent({
            agent_id: "sub-1",
            parent_tool_use_id: "call-subagent",
            agent_type: "reviewer",
            description: "Audit ADR-0007",
            duration_ms: 950,
            total_tokens: 320
          })
        ],
        workflows: [
          makeWorkflow({
            run_id: "wf-run-1",
            parent_tool_use_id: "call-workflow",
            workflow_name: "wave-verify",
            status: "complete",
            agent_count: null,
            duration_ms: 4100,
            total_tokens: 2100
          })
        ],
        workflow_agents: [
          makeWorkflowAgent({
            agent_id: "wa-1",
            run_id: "wf-run-1",
            phase: "author",
            label: "Initial Author",
            state: "running",
            tokens: null,
            duration_ms: null
          }),
          makeWorkflowAgent({
            agent_id: "wa-1",
            run_id: "wf-run-1",
            phase: null,
            label: "Final Author",
            model: "claude-opus-4-6",
            state: "complete",
            tokens: 1500,
            duration_ms: 2800,
            tool_calls: 6
          }),
          makeWorkflowAgent({
            agent_id: "wa-2",
            run_id: "wf-run-1",
            phase: "verify",
            label: "Verifier",
            state: "complete",
            tokens: 600,
            duration_ms: 1300,
            tool_calls: 2
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    expect(detail.subagents).toHaveLength(1)
    expect(detail.workflows).toHaveLength(1)
    expect(detail.workflows[0]?.agent_count).toBe(2)
    expect(detail.workflows[0]?.agents).toEqual([
      {
        agent_id: "wa-1",
        phase: "author",
        label: "Final Author",
        model: "claude-opus-4-6",
        state: "complete",
        tokens: 1500,
        duration_ms: 2800,
        tool_calls: 6
      },
      {
        agent_id: "wa-2",
        phase: "verify",
        label: "Verifier",
        model: null,
        state: "complete",
        tokens: 600,
        duration_ms: 1300,
        tool_calls: 2
      }
    ])

    const calls = detail.messages[0]?.tool_calls ?? []
    expect(calls[0]?.subagent?.agent_id).toBe("sub-1")
    expect(calls[1]?.workflow?.run_id).toBe("wf-run-1")
    expect(calls[1]?.workflow?.agents).toHaveLength(2)
  })

  test("extracts line-numbered old_new diffs across old_string/new_string, oldText/newText, and old_str/new_str and bounds 2,000-line context", () => {
    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "m-edits",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use"
          })
        ],
        tool_calls: [
          makeToolCall({
            id: "tc-edit-1",
            message_uuid: "m-edits",
            name: "Edit",
            input_json: JSON.stringify({
              file_path: "src/a.ts",
              old_string: "const a = 1\nconst b = 2\nexport { a, b }",
              new_string: "const a = 1\nconst b = 20\nconst c = 30\nexport { a, b }"
            })
          }),
          makeToolCall({
            id: "tc-edit-2",
            message_uuid: "m-edits",
            name: "edit_file",
            input_json: JSON.stringify({
              path: "src/b.ts",
              oldText: "alpha\nbeta",
              newText: "alpha\ngamma"
            })
          }),
          makeToolCall({
            id: "tc-edit-3",
            message_uuid: "m-edits",
            name: "str_replace",
            input_json: JSON.stringify({
              path: "src/c.ts",
              old_str: "x = 1",
              new_str: "x = 2"
            })
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    const calls = detail.messages[0]?.tool_calls ?? []
    const firstDiff = calls[0]?.diff
    expect(calls[0]?.file_path).toBe("src/a.ts")
    expect(calls[0]?.input_summary).toBe("src/a.ts")
    expect(firstDiff).toEqual({
      kind: "old_new",
      file_path: "src/a.ts",
      additions: 2,
      deletions: 1,
      lines: [
        { kind: "context", old_line: 1, new_line: 1, text: "const a = 1" },
        { kind: "del", old_line: 2, new_line: null, text: "const b = 2" },
        { kind: "add", old_line: null, new_line: 2, text: "const b = 20" },
        { kind: "add", old_line: null, new_line: 3, text: "const c = 30" },
        { kind: "context", old_line: 3, new_line: 4, text: "export { a, b }" }
      ]
    })

    expect(calls[1]?.diff?.kind).toBe("old_new")
    expect(calls[1]?.diff?.file_path).toBe("src/b.ts")
    expect(calls[1]?.diff?.additions).toBe(1)
    expect(calls[1]?.diff?.deletions).toBe(1)

    expect(calls[2]?.diff?.kind).toBe("old_new")
    expect(calls[2]?.diff?.file_path).toBe("src/c.ts")

    // Verify 2,000-line file edit stays compact and bounds context > 6 lines with "⋯ N unchanged lines ⋯"
    const bigOldLines = Array.from({ length: 2000 }, (_, i) => `line ${i + 1}`)
    const bigNewLines = [...bigOldLines]
    bigNewLines[999] = "line 1000 updated"
    const bounded = computeOldNewDiff(
      bigOldLines.join("\n"),
      bigNewLines.join("\n"),
      "src/huge.ts"
    )
    expect(bounded.additions).toBe(1)
    expect(bounded.deletions).toBe(1)
    expect(bounded.lines.length).toBe(16)
    expect(bounded.lines[0]).toEqual({
      kind: "header",
      old_line: null,
      new_line: null,
      text: "⋯ 993 unchanged lines ⋯"
    })
    expect(bounded.lines[1]?.old_line).toBe(994)
    expect(bounded.lines[6]?.old_line).toBe(999)
    expect(bounded.lines[7]).toEqual({
      kind: "del",
      old_line: 1000,
      new_line: null,
      text: "line 1000"
    })
    expect(bounded.lines[8]).toEqual({
      kind: "add",
      old_line: null,
      new_line: 1000,
      text: "line 1000 updated"
    })
    expect(bounded.lines[9]?.old_line).toBe(1001)
    expect(bounded.lines[14]?.old_line).toBe(1006)
    expect(bounded.lines[15]).toEqual({
      kind: "header",
      old_line: null,
      new_line: null,
      text: "⋯ 994 unchanged lines ⋯"
    })
  })

  test("parses raw-string *** Begin Patch and standard unified diffs without counting +++/---/*** markers", () => {
    const rawPatch = [
      "*** Begin Patch",
      "*** Update File: src/app/session-detail.ts",
      "@@",
      " const x = 1",
      "-const y = 2",
      "+const y = 3",
      "+const z = 4",
      "*** End Patch"
    ].join("\n")

    const standardUnified = [
      "--- a/packages/core/index.ts",
      "+++ b/packages/core/index.ts",
      "@@ -10,3 +10,4 @@",
      " import { a } from './a.js'",
      "-export const version = 1",
      "+export const version = 2",
      "+export const ready = true",
      " export { a }"
    ].join("\n")

    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "m-patch",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use"
          })
        ],
        tool_calls: [
          makeToolCall({
            id: "tc-raw-string-patch",
            message_uuid: "m-patch",
            name: "apply_patch",
            // JSON-encoded raw string, as emitted by custom_tool_call payloads!
            input_json: JSON.stringify(rawPatch)
          }),
          makeToolCall({
            id: "tc-object-patch",
            message_uuid: "m-patch",
            name: "patch",
            input_json: JSON.stringify({ patch: standardUnified })
          })
        ]
      })
    )
    decodeSessionDetail(detail)

    const calls = detail.messages[0]?.tool_calls ?? []

    const beginPatchCall = calls[0]
    expect(beginPatchCall?.file_path).toBe("src/app/session-detail.ts")
    expect(beginPatchCall?.input_summary).toBe("src/app/session-detail.ts")
    expect(beginPatchCall?.diff?.kind).toBe("unified")
    expect(beginPatchCall?.diff?.file_path).toBe("src/app/session-detail.ts")
    expect(beginPatchCall?.diff?.additions).toBe(2)
    expect(beginPatchCall?.diff?.deletions).toBe(1)
    expect(beginPatchCall?.diff?.lines.map((l) => l.text).join("\n")).toBe(rawPatch)

    const stdCall = calls[1]
    expect(stdCall?.file_path).toBe("packages/core/index.ts")
    expect(stdCall?.diff?.kind).toBe("unified")
    expect(stdCall?.diff?.additions).toBe(2)
    expect(stdCall?.diff?.deletions).toBe(1)
    expect(stdCall?.diff?.lines.map((l) => l.text).join("\n")).toBe(standardUnified)
    const delLine = stdCall?.diff?.lines.find((l) => l.kind === "del")
    const addLines = stdCall?.diff?.lines.filter((l) => l.kind === "add") ?? []
    expect(delLine?.old_line).toBe(11)
    expect(addLines.map((l) => l.new_line)).toEqual([11, 12])

    expect(parseUnifiedPatch("just a plain string without diff markers")).toBeNull()
  })

  test("preserves visible is_meta === 1 messages as system evidence and never parses <system-reminder> or branches on provider source", () => {
    const buildRowsForSource = (source: string): SessionRowsResult =>
      makeSessionRows({
        session: makeSession({ source }),
        messages: [
          makeMessage({
            uuid: "m-meta-evidence",
            timestamp: "2026-06-10T10:00:00Z",
            type: "user",
            role: "user",
            content_type: "text",
            is_meta: 1,
            harness_kind: "environment",
            visibility: "visible",
            source,
            text: "Working directory: /workspace/obelisk"
          }),
          makeMessage({
            uuid: "m-user-literal-xml",
            timestamp: "2026-06-10T10:00:01Z",
            type: "user",
            role: "user",
            content_type: "text",
            is_meta: 0,
            visibility: "visible",
            source,
            text: "<system-reminder>User discussing XML tags literally; must stay is_meta: 0 and unstripped!</system-reminder>"
          }),
          makeMessage({
            uuid: "m-assistant",
            timestamp: "2026-06-10T10:00:02Z",
            type: "assistant",
            role: "assistant",
            content_type: "text",
            is_meta: 0,
            visibility: "visible",
            source,
            text: "Understood."
          })
        ],
        total_visible_messages: 3
      })

    const claudeDetail = assembleSessionDetail(buildRowsForSource("claude"))
    const codexDetail = assembleSessionDetail(buildRowsForSource("codex"))
    const piDetail = assembleSessionDetail(buildRowsForSource("pi"))
    const futureDetail = assembleSessionDetail(buildRowsForSource("brand-new-provider-2027"))

    decodeSessionDetail(claudeDetail)
    decodeSessionDetail(futureDetail)

    // Zero provider branching: assembled messages are 100% identical across all source strings.
    expect(claudeDetail.messages).toEqual(codexDetail.messages)
    expect(claudeDetail.messages).toEqual(piDetail.messages)
    expect(claudeDetail.messages).toEqual(futureDetail.messages)

    // Visible is_meta === 1 stays in messages as visible system evidence.
    expect(claudeDetail.messages[0]?.is_meta).toBe(1)
    expect(claudeDetail.messages[0]?.harness_kind).toBe("environment")

    // Zero text heuristics: <system-reminder> in a canonical is_meta: 0 message is untouched.
    expect(claudeDetail.messages[1]?.is_meta).toBe(0)
    expect(claudeDetail.messages[1]?.text).toBe(
      "<system-reminder>User discussing XML tags literally; must stay is_meta: 0 and unstripped!</system-reminder>"
    )
  })

  test("assembles full subagent detail timeline with thinking, tool result attachment, and diffs", () => {
    const subagentRows: SubagentRowsResult = {
      agent_id: "worker-sub-7",
      messages: [
        makeMessage({
          uuid: "sub-think",
          agent_id: "worker-sub-7",
          timestamp: "2026-06-10T10:00:00Z",
          type: null,
          role: "assistant",
          content_type: "thinking",
          text: "Inspecting target module"
        }),
        makeMessage({
          uuid: "sub-answer",
          agent_id: "worker-sub-7",
          timestamp: "2026-06-10T10:00:01Z",
          type: null,
          role: "assistant",
          content_type: "text",
          text: "Applying fix"
        }),
        makeMessage({
          uuid: "sub-tool",
          agent_id: "worker-sub-7",
          timestamp: "2026-06-10T10:00:02Z",
          type: "assistant",
          role: "assistant",
          content_type: "tool_use",
          text: ""
        }),
        makeMessage({
          uuid: "sub-result",
          agent_id: "worker-sub-7",
          timestamp: "2026-06-10T10:00:03Z",
          type: "user",
          role: "user",
          content_type: "tool_result",
          text: ""
        })
      ],
      tool_calls: [
        makeToolCall({
          id: "sub-tc-1",
          message_uuid: "sub-tool",
          name: "Edit",
          input_json: JSON.stringify({
            file_path: "src/sub.ts",
            old_string: "let ok = false",
            new_string: "const ok = true"
          })
        })
      ],
      tool_results: [
        makeToolResult({
          tool_use_id: "sub-tc-1",
          message_uuid: "sub-result",
          content: "Updated src/sub.ts",
          is_error: 0
        })
      ]
    }

    const detail = assembleSubagentDetail(subagentRows)
    decodeSubagentDetail(detail)

    expect(detail.agent_id).toBe("worker-sub-7")
    expect(detail.messages).toHaveLength(1)
    expect(detail.messages[0]?.uuid).toBe("sub-answer")
    expect(detail.messages[0]?.type).toBe("assistant")
    expect(detail.messages[0]?.thinking).toBe("Inspecting target module")
    expect(detail.messages[0]?.tool_calls).toHaveLength(1)
    expect(detail.messages[0]?.tool_calls[0]?.diff?.kind).toBe("old_new")
    expect(detail.messages[0]?.tool_calls[0]?.result?.content).toBe("Updated src/sub.ts")
    expect(detail.messages[0]?.tool_calls[0]?.result?.is_error).toBe(false)
  })

  test("derives concise single-line input_summary across command, query, pattern, malformed JSON, and empty inputs, and preserves truncated pagination counts", () => {
    const longCommand = `bun test ${"packages/core/tests/very-long-path-segment/".repeat(4)}`
    const addFilePatch = [
      "*** Begin Patch",
      "*** Add File: src/new-file.ts",
      "+export const created = 1",
      "+export const second = 2",
      "*** End Patch"
    ].join("\n")

    const detail = assembleSessionDetail(
      makeSessionRows({
        messages: [
          makeMessage({
            uuid: "m-summaries",
            timestamp: "2026-06-10T10:00:00Z",
            type: "assistant",
            role: "assistant",
            content_type: "tool_use"
          })
        ],
        tool_calls: [
          makeToolCall({
            id: "tc-cmd",
            message_uuid: "m-summaries",
            name: "Bash",
            input_json: JSON.stringify({ command: "git status\n--short" })
          }),
          makeToolCall({
            id: "tc-long",
            message_uuid: "m-summaries",
            name: "Bash",
            input_json: JSON.stringify({ command: longCommand })
          }),
          makeToolCall({
            id: "tc-pattern",
            message_uuid: "m-summaries",
            name: "Grep",
            input_json: JSON.stringify({ pattern: "canonicalVisibility", path: "src" })
          }),
          makeToolCall({
            id: "tc-malformed",
            message_uuid: "m-summaries",
            name: "Custom",
            input_json: '{"truncated_json": "still renders safely'
          }),
          makeToolCall({
            id: "tc-empty",
            message_uuid: "m-summaries",
            name: "Noop",
            input_json: "{}"
          }),
          makeToolCall({
            id: "tc-add-patch",
            message_uuid: "m-summaries",
            name: "apply_patch",
            input_json: JSON.stringify(addFilePatch)
          })
        ],
        total_visible_messages: 500,
        truncated: true
      })
    )
    decodeSessionDetail(detail)

    expect(detail.truncated).toBe(true)
    expect(detail.total_visible_messages).toBe(500)

    const calls = detail.messages[0]?.tool_calls ?? []
    expect(calls[0]?.input_summary).toBe("git status --short")
    expect(calls[1]?.input_summary?.length).toBe(120)
    expect(calls[1]?.input_summary?.endsWith("…")).toBe(true)
    expect(calls[2]?.input_summary).toBe("canonicalVisibility")
    expect(calls[3]?.input_summary).toBe('{"truncated_json": "still renders safely')
    expect(calls[4]?.input_summary).toBeNull()
    expect(calls[5]?.file_path).toBe("src/new-file.ts")
    expect(calls[5]?.diff?.kind).toBe("unified")
    expect(calls[5]?.diff?.additions).toBe(2)
    expect(calls[5]?.diff?.deletions).toBe(0)
  })
})
