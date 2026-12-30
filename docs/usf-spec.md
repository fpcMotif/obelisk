# USF (Universal Session Format) specification

**Version:** 1 (draft)

**Status:** draft, for discussion. The reference implementation of assembly and validation is `packages/core/src/usf.ts` (`assembleUsf`, `publishedUsf`, `validateUsf`). It is not connected to the index or the app yet. Masking, turn IDs, storage and ATIF export live in the Cairn prototype.

**Date:** 2026-11-17

## 1. Overview

USF (Universal Session Format) is one public, versioned representation of a session. Adapters turn the records of each harness into it, and consumers only read it:

- Obelisk's index (persist writes it as SQLite rows)
- the session detail in the desktop app
- the snapshots Cairn publishes
- export to ATIF (Agent Trajectory Interchange Format)

The existing `TranscriptRecord` (`packages/core/src/providers/types.ts`) does not play this role, because it is shaped for SQLite:

- A tool call and its result are two separate records linked by an ID, and sub-agents and workflows are further records.
- Some records only matter to the index: `message-turn-duration`, `delete-session`, and `session` with its local path and count mode.
- Whether a person typed a user message has to be inferred from three places: `role`, `is_meta`, and whether it carries a tool result.
- There are no turns.

`assembleSessionDetail()` already does part of the assembly (messages carry their tool calls, and calls carry their results, sub-agents and workflows). USF makes that shape a public format and adds turns.

## 2. Goals and non-goals

Goals:

- A session has one public form, whatever harness it came from.
- Turns are first-class. Each submission by a person starts a turn, and everything until the next submission belongs to it.
- A turn holds ordered steps with no further levels. A tool call and its result are one step.
- Text is not truncated.
- The written form is byte-for-byte deterministic (section 6), so turns can be hashed.
- It can be exported to ATIF (section 8).

Non-goals:

- It does not replace the SQLite tables. Persist still derives rows from USF.
- Import from ATIF is not guaranteed.
- It does not record training data (token IDs, log probabilities).
- Steps in a turn are not grouped by model call. An agent usually calls the model many times to answer one message, and the output of each call is a few adjacent steps here, not a level of its own.

## 3. Structure

There are three levels: session, turn, step.

```json
{
  "usf": 1,
  "harness": { "name": "claude", "version": "2.1.0" },
  "id": "…",
  "title": "…",
  "git_branch": "main",
  "turns": [
    {
      "steps": [
        { "by": "human", "id": "u1", "at": "2026-03-01T10:00:00.000Z", "content": "Switch the login to OAuth" },
        { "by": "agent", "kind": "reasoning", "id": "a1", "at": "2026-03-01T10:00:03.000Z", "model": "…", "content": "Look at the current code first." },
        { "by": "agent", "kind": "text", "id": "a2", "at": "2026-03-01T10:00:04.000Z", "model": "…", "content": "I will read the auth module first." },
        {
          "by": "agent", "kind": "tool", "id": "a3", "at": "2026-03-01T10:00:04.000Z", "model": "…",
          "tool": { "id": "c1", "name": "Read", "input": { "file_path": "src/auth.ts" } },
          "file": "src/auth.ts",
          "result": { "at": "2026-03-01T10:00:05.000Z", "content": "…", "error": false }
        },
        { "by": "harness", "kind": "compaction", "id": "h1", "at": "…", "content": "… summary …" }
      ]
    }
  ]
}
```

### 3.1 Session

| Field | Type | Meaning |
| --- | --- | --- |
| `usf` | integer | Format version, currently 1 |
| `harness` | `{ name, version }` | The harness that produced the session. `name` is today's `source` |
| `id` | string | Session ID |
| `title` | string or null | |
| `git_branch` | string or null | Git branch of the session. Adapters give one value per session today |
| `started_by` | `agent`, or absent | A sub-agent started this session. It has no `human` steps, what the parent agent handed over is a `task`, and the whole session is one turn. Absent means a person started it, or the harness did not say |
| `turns` | array of turns | In order |

Local facts (`jsonl_path`, project path) are not in USF. Consumers store them separately.

A session stored as its own file has a name ending in `.usf.json`.

### 3.2 Turn

A turn starts at a `human` step and runs until the next one. Steps before the first submission belong to the first turn and come before its `human` step.

A turn has one field, `steps`. Turn IDs and parent turns belong to the published form (section 7).

### 3.3 Step

Every step has:

| Field | Type | Meaning |
| --- | --- | --- |
| `by` | `human`, `agent`, `harness` | Who produced it |
| `id` | string | Unique within the session. The harness's own ID when it has one |
| `at` | time or null | Written as in section 4. A value the harness wrote here that is not a readable time counts as absent |
| `state` | `inactive`, `hidden`, or absent | Only in the local form. Same meaning as `visibility` in ADR-0007. Absent means currently visible |
| `skill` | string, or absent | Name of the skill the harness attributes this step to |

**`human`: what a person submitted.** It adds one field, `content` (3.5). Messages that bring back a tool result and messages the harness wrote are not `human`. One submission is one step: parts such as text plus an image share one `content` and are not split.

**`agent`: one piece of model output**, told apart by `kind`:

| `kind` | Extra fields | Meaning |
| --- | --- | --- |
| `text` | `content` | Body text |
| `reasoning` | `content` | Text of the reasoning |
| `tool` | `tool`, `presentation`, `file`, `result`, `run` | One tool call (3.4) |
| `run` | `run` | A sub-agent run whose starting call the records do not name (3.4) |

`content` of `text` and `reasoning` may be an empty string: the harness recorded the output but kept no text, which is common for Claude Code's reasoning. Keep such steps, because they show that the model was called here. A message with only tool calls and no text is not a step of its own. The tool call is the step.

`agent` steps have two more optional fields: `model` (model name) and `usage` (`{ input, cached, output }`, all integers; `input` includes cache hits and `cached` is how many of them were hits). `run` steps have neither, because the usage is on the sub-agent's own steps.

When one model message starts several tool calls, each call is a step and the message's `usage` is only on the first. USF has no "same message" level.

**`harness`: what the harness itself put into the context.**

| Field | Meaning |
| --- | --- |
| `kind` | `compaction` (summary left after compaction), `recap` (look back after the person was away), `interruption` (request interrupted), `command` (wrapper of a slash command), `reminder` (system reminder), `skill` (skill instructions), `attachment` (attached file), `task` (task handed to a sub-agent), `error` (error the harness wrote when a model call failed), `result` (tool result whose call is not in the records), `notification` (sent back when background work ends, such as the result of a sub-agent or background task), `other` |
| `content` | See 3.5 |
| `model`, `usage` | Optional, same meaning as in `agent` steps. Only present when the harness called the model itself, for example to compact |

Notices the harness writes in the assistant's name (such as a change of model) are also `harness` steps, not `agent` steps.

### 3.4 Tool calls

A step whose `kind` is `tool`:

| Field | Meaning |
| --- | --- |
| `tool` | `{ id, name, input }`. `input` is a JSON value, not JSON text |
| `presentation` | `skill`, or absent. Says that the call starts a skill. The desktop app uses it to choose how to show it |
| `file` | Path of the file the call works on, omitted when there is none. The adapter reads it from each tool's input, so consumers need not know which argument holds the path |
| `result` | `{ at, content, error }`. `error` is a boolean. Omitted while there is no result |
| `run` | The sub-agent this call started: `{ agent: { id, type, description }, steps: [...] }`. The steps are as above but contain no `human`. The task it received is a `harness` step with `kind: "task"` |

A result hangs on its call and is not a step of its own. Its time is in `result.at`. There is one exception: when the result exists but its call is not in the records, it is a `harness` step with `kind: "result"`, and `extra.error` says whether it failed.

A sub-agent run is written in one of two ways:

- The records say which call started it: it goes in that call's `run`.
- The records do not say: it is an `agent` step of its own with `kind: "run"`, whose only content field is `run` and whose `id` is the sub-agent's ID. It is placed at the time of its own first step.

`run` has the same shape in both, and a sub-agent can have sub-agents of its own. USF does not guess which call an unattributed sub-agent belongs to.

### 3.5 Content

Content is a string or an array of parts:

- `{ "type": "text", "text": "…" }`
- `{ "type": "image", "media_type": "image/png", "blob": { "sha256": "…", "bytes": 12345 } }`
- `{ "type": "file", "media_type": "…", "blob": { … } }`

Images and very large content are stored separately, and USF holds only their hash and size. USF does not say where they are stored.

## 4. Rules

- Times follow RFC 3339: date, `T`, time, then `Z` or an offset, preferably `YYYY-MM-DDTHH:mm:ss.sssZ`. A value that cannot be read as a time is not a time and becomes `null`.
- Step order follows the messages. Messages keep the order the adapter gives and are not sorted by time, because times can be missing or equal. A tool call sits at its message, whenever the adapter emitted the call record: adapters differ, and some emit calls before all messages and others after. A summary sits where the adapter emitted it: a compaction summary logically precedes the history it kept, while its time is when the compaction happened, so it cannot be placed by time.
- Numbers are integers only.
- Text is not truncated. Whether Obelisk's index truncates is a matter for persist when it writes rows (this touches the round-trip invariant of ADR-0007, see section 9).
- Absent fields are omitted, not written as `null`. The exceptions are `at`, `title` and `git_branch`, which are `null` when absent.
- Unknown fields are not allowed. Extensions go only in the optional `extra` object of a step, whose content follows the same rules (integers only, no truncation).

## 5. How to get it from today's records

| USF | Today's record | What is missing |
| --- | --- | --- |
| Turn boundaries | Position of the `human` steps | |
| `human` step | `message` with `role` `user`, empty `harness_kind`, not `is_meta`, `content_type` not `tool_result`, not in a sub-agent, in a session no sub-agent started. Adjacent messages with the same time, each naming the previous as its parent, are parts of one submission and become one step | Nothing marks the parts explicitly, so only these three conditions identify them |
| `harness` step | `message` with a `harness_kind` (whatever its role or `is_meta`), `message` with `is_meta`, `message` whose role is neither `user` nor `assistant`, and `summary` | `kind` is `harness_kind`. Assembly does not read message text to guess (ADR-0007). When `harness_kind` is empty, assembly adds only two kinds that the structure shows: `task` (user messages in a sub-agent or in a session a sub-agent started) and `result`. The rest is `other`. The `kind` of a `summary` comes from its `source`. No adapter gives `attachment` yet, because they do not emit attachments |
| `started_by` of a session | `started_by` of `session`. A session also counts as started by a sub-agent when a `subagent` record of another session points at it and the parent is not in the records | |
| `agent` step, `text` and `reasoning` | Assistant `message` with `content_type` `text` or `thinking`, including empty `text` | |
| `agent` step, `tool` | `tool_call` plus the `tool_result` with the same `tool_use_id`. A `message` with `content_type` `tool_result` is not a step, unless its text differs from the result | |
| `harness` step, `result` | `tool_result` without a matching `tool_call` | |
| `file` | `file_path` of `tool_call`, else of `tool_result` | |
| `presentation` | `presentation` of `tool_call` | |
| `skill` | `skill` of `message`. Tool steps use that of their message | |
| `git_branch` | `git_branch` of `session` | Every source record has a branch, but adapters keep only the last |
| `model`, `usage` | `model`, `input_tokens`, `output_tokens` of `message` | No separate count of cache hits. Usage is repeated, see section 10 |
| `run` | `subagent` record plus that sub-agent's `message` records: either in the same session carrying its `agent_id`, or in a session of its own whose ID is `agent_id`. With `parent_tool_use_id` it hangs on that call, without it is a `run` step | OpenCode gives no `parent_tool_use_id`, see 5.1 |
| `state` | `visibility` | Claude's adapter marks every message visible |
| Images, attached files | None | Adapters do not emit them today |

The assembly in this table needs nothing new from adapters. The last column lists what is still wrong or incomplete afterwards.

Assembly sits in front of persist. Its input is the `TranscriptRecord` stream an adapter hands to persist, and the rules are the same for every adapter: it does not look at the harness and does not read message text. Unlike persist, it needs the records of every unit of a session together, from a complete parse (`cursor = null`). Records of an incremental parse are rejected.

Not carried into USF: `workflow` and `workflow_agent` (section 11), `message-turn-duration`, and `cwd`, `parent_uuid` and `is_sidechain` of `message`.

A session that is a sub-agent of another session is nested in the parent's `run` and not exported on its own. It stands alone only when the parent is absent.

### 5.1 The check on adapter samples

In November 2026 this assembly ran over Obelisk's own test samples: the 12 adapters of that time, 26 groups of samples, 72 sessions. Every `message`, `tool_call`, `tool_result`, `summary` and `subagent` record landed in a step, and the token totals matched. The resulting USF passed validation, could be masked, given turn IDs and split into database rows, and every exported ATIF file passed Harbor's reference validator. The samples are small test samples, not real volumes. Some of those adapters have since been removed from Obelisk. The table below covers only current ones.

The assembly rules are the same for all adapters and none was written for one harness. Adapters do not hand over records in the same way, though. Assembly absorbs these differences today, and it would be worth unifying them in the adapters:

| Difference | Today |
| --- | --- |
| Which call started a sub-agent | Claude and Codex say. OpenCode does not, so its sub-agents can only be `run` steps |
| The task given to a sub-agent | An ordinary user message, recognized by being inside the sub-agent. Antigravity's adapter marks it `harness_kind: task` itself |
| Sessions started by a sub-agent | Claude and Codex fold sub-agents into the parent session. OpenCode keeps a separate session when the parent is absent. The adapter then sets `started_by` on the session |
| Kinds of harness content | Adapters give `harness_kind` from fields in the source. Some Claude and Codex wrappers can only be recognized by their fixed opening text, which the adapter does. What the source does not explain is `other` |
| Messages that bring back a tool result | The role is `user`, or `toolResult` (OMP, Pi). Some repeat the text of the result on the message |
| Notifications the harness wrote | OpenCode uses the `system` role |
| Parts of one message | Pi emits one record per content block, the others one record per message |
| Order of records | Nothing says when records other than messages are emitted: before all messages, after them, or between them. Assembly puts tool calls back at their message. A summary has no message, so the adapter must emit it at its place. Nothing requires messages to be in time order either. The Obelisk app sorts by time |
| `source` of `summary` | Obelisk's documents define it as the kind of summary, not its origin, but there is no shared vocabulary: `away_summary` (Claude), `compaction` (OpenCode), `pi:compaction` and `pi:branch_summary` (Pi), and the same two with `omp:` (OMP) |
| Images | Only Pi emits a placeholder text |

### 5.2 Using the reference implementation

After building core, import `assembleUsf`, `publishedUsf` and `validateUsf` from `@obelisk/core/usf`. The caller collects every unit of the related sessions, parses each completely with `provider.parse(unit, null)`, and passes the records to `assembleUsf(records)`. The result holds `sessions`, a count of duplicate messages and a count of record kinds that were not carried.

The assembler does not truncate text, but it cannot restore what an adapter already cut. A caller that needs full text must lift the parse limit first with `setTextLimit(Infinity)` from `@obelisk/core/parsing` and restore the old value afterwards. The setting is process-wide and must not change while an index job runs.

`publishedUsf` only removes steps that are not currently visible. It does not mask secrets or create turn hashes, and it does not make the result safe to publish. `validateUsf` checks structure, field types and format rules. It does not check that content is masked, that blobs exist, or that turn hashes are right.

A tool result without a message is kept as `harness/result` with time `null`. A child session with only sub-agent messages, or with an empty main timeline, keeps its descendants. Subtrees without their parent are assembled ancestors first, so input order cannot cause duplicate exports. A cycle of parent sessions is rejected. A `run` without a call is inserted by its actual time (offsets included), and existing steps are not reordered.

The tests of every built-in adapter check their samples with `tests/harness-conformance.mjs`: every `is_meta` message and every message whose role is neither user nor assistant needs a `harness_kind`, and both forms of the assembled USF must validate. `tests/provider-harness-conformance.test.mjs` makes sure no adapter is left out. This check cannot see a message that the harness wrote but that looks like model output. Each adapter's own tests must cover that.

In this repository, `tests/usf.test.mjs` covers the Codex, OMP and Pi fixtures and format regressions, and `tests/core-package-build.test.mjs` covers the exports of the built package. `npm test` and the full test run of the CLI's CI execute them. The end-to-end check in 5.1 lives in the Cairn prototype outside this repository, and this repository's CI does not promise it.

## 6. Deterministic form

To hash a turn, write it with RFC 8785 (JSON Canonicalization Scheme): keys sorted by UTF-16 code units, no whitespace, strings escaped as ECMAScript's `JSON.stringify` does. Strings must be valid Unicode.

The assembly from today's records to USF is in `packages/core/src/usf.ts` (checked as described in 5.1). The Cairn prototype adds masking, turn IDs, storage from USF and ATIF export on top. It compared turn IDs between JavaScript and Go using the same form, and its exported ATIF passed Harbor's reference validator.

## 7. Two forms

| | Local form | Published form |
| --- | --- | --- |
| Used in | Obelisk's index and app | Cairn's snapshots |
| Scope | All steps, may carry `state` | Only currently visible steps, no `state` |
| Sensitive content | As is | Masked. Steps may carry `masks`, which record the field and position of each placeholder |
| Turn | Only `steps` | Also `v`, `parent` and the turn ID, which is a hash of the turn's content |

The other rules of the published form (masking, pushing) belong to Cairn and are not in this document. Session fields (`title`, `git_branch`) are not in turns, and Cairn decides where they go when publishing.

## 8. Export to ATIF

This maps to ATIF 1.8. A step in ATIF is meant to be one model call. Here one USF step becomes one ATIF step, so a model call can become a few adjacent steps. ATIF's structure allows that, and `llm_call_count` is left out.

| USF | ATIF |
| --- | --- |
| session | Root object: `schema_version`, `session_id`, `agent.name`, `agent.version` |
| `human` step | Step with `source: "user"`, `message` is the content |
| `harness` step | Step with `source: "system"`, `message` is the content |
| `harness` step, `kind: "compaction"` | Same, plus `extra.context_management = { type: "compaction", boundary: "replace" }` |
| `agent` step, `text` | Step with `source: "agent"`, `message` is the content |
| `agent` step, `reasoning` | Step with `source: "agent"`, `message` is an empty string, `reasoning_content` is the content |
| `agent` step, `tool` | Step with `source: "agent"`, `message` is an empty string. One entry in `tool_calls` (`tool_call_id`, `function_name`, `arguments`; an `input` that is not an object is wrapped as `{ "input": … }`). One entry in `observation.results` (`source_call_id`, `content`, with `error` in `extra.is_error`). `file` and `presentation` go in the call's `extra` |
| `run` (on a call) | A trajectory in the root's `subagent_trajectories[]` with `agent.id` as `trajectory_id`. The matching result carries `subagent_trajectory_ref` |
| `agent` step, `run` | Step with `source: "agent"`, `message` is an empty string. One entry in `observation.results` with only `subagent_trajectory_ref` |
| `model`, `usage` of a `harness` step | `extra.model`, `extra.usage` of the step (ATIF allows model and usage only on agent steps) |
| `model`, `usage` | `model_name`; `metrics`: `prompt_tokens`, `cached_tokens`, `completion_tokens` |
| Image | `ContentPart`, with `source.path` set to the address the consumer gives |
| Order of steps | `step_id` counts up from 1 and does not restart at a turn |
| Boundary and ID of a turn | `extra.turn` of each step |
| `skill` | `extra.skill` of the step |
| `git_branch` | `extra.git_branch` of the root object |
| `started_by` | `extra.started_by` of the root object |

Dropped on export: steps whose `state` is not currently visible. A `kind` without an ATIF convention is kept in `extra.kind`.

ATIF does not allow a trajectory without steps. A session without steps is therefore not exported, and a sub-agent without steps gets no trajectory. Only its description stays, in `extra.subagent` of the step that points to it.

Another planned export target is Hugging Face's session trace format, which the Hub viewer reads. It has only messages, with no notion of turns, tool errors or sub-agents, so it is for display only. It is not built yet.

## 9. Not settled yet

One point, which does not block further work:

- **Relation to ADR-0007.** ADR-0007 requires direct assembly and assembly after a SQLite round trip to be equal. USF does not truncate, while the index does. Decide when USF is connected to persist: either the index also stores full text, or the invariant is reworded.

## 10. Handled with a default

The draft already has an approach for these. Change them if you disagree:

- **How to get USF**: adapters stay as they are, and today's records are converted in one place.
- **Steps before the first submission** join the first turn.
- **Step order** follows the messages, see section 4.
- **Several tool calls in one message** are one step each, and "same message" is not kept. When counting messages, Obelisk's index therefore counts one and USF counts one per call.
- **`extra`** stays, only on steps, under the same rules as other fields.
- **Usage** is kept as is in `usage`. Claude Code writes the output of one model call as several records that each carry the usage of that call (in 6 sessions on one machine this was so for 814 of 1,054 model calls, and adding every record gave 2.57 times the output tokens of counting each call once), so `usage` cannot simply be added up. If exact totals are needed later, an optional field on `agent` steps that names the call is enough, without changing the structure. The same field would remove the difference in message counts above.

## 11. Left until needed

- How to represent workflows (Claude's workflow runs). `workflow` and `workflow_agent` records are not read now: sub-agents in a workflow become `run` steps, without the call they belong to, their phase or their state. When one call starts several sub-agents, `run` can hold only one. Carrying that relation would need it to hold several.
- Corner cases such as sub-agents without steps and child sessions on their own use the simplest approach for now.
