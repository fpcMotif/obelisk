// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
import ObeliskLoomCore

final class SessionDetailParityTests: XCTestCase {
    func testRichSessionDetailAssemblyVerifiesAllAdr0007Rules() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-session-detail")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        let detail = try XCTUnwrap(try db.loadSessionDetail(sessionId: "sess-claude-rich"))
        XCTAssertEqual(detail.id, "sess-claude-rich")
        XCTAssertEqual(detail.source, "claude")
        XCTAssertFalse(detail.isSubagent)

        // 1. Visibility gate: hidden and inactive messages & inactive summaries are excluded.
        let assembledUuids = detail.messages.map(\.uuid)
        XCTAssertFalse(assembledUuids.contains("m-03-hidden"))
        XCTAssertFalse(assembledUuids.contains("m-03-inactive"))
        XCTAssertEqual(detail.summaries.map(\.id), ["sum-visible-1"])
        XCTAssertEqual(detail.summaries.first?.inputTokens, 500)
        XCTAssertEqual(detail.summaries.first?.outputTokens, 80)

        // 2. Main timeline excludes subagent `sub-1` messages (`agent_id != session_id`).
        XCTAssertFalse(assembledUuids.contains(where: { $0.hasPrefix("m-sub1-") }))

        // 3. Expected merged AssembledMessage sequence on main timeline:
        //    [0] m-01-meta (visible system meta)
        //    [1] m-02-user (user prompt)
        //    [2] m-04-resp (parent-linked thinking :1 + :2 attached at identical timestamp)
        //    [3] m-04b-user (user turn boundary)
        //    [4] m-04c-plan (assistant text merged with trailing m-05-tu1 & m-08-tu2 across m-06-tr-attached & m-07-tr-orphan-empty & m-09-tr2!)
        //    [5] m-09b-user (user turn boundary before skill)
        //    [6] m-10-skill-tu (skillOnly == true, skill_instructions m-12-skill-md attached, NOT merged with m-13-tu-after-skill!)
        //    [7] m-13-tu-after-skill (merged with m-14-tu-workflow across m-13b-tr & m-14b-tr!)
        //    [8] m-17-final-assistant (sequential thinking m-15-think-a + m-16-think-b merged!)
        //    [9] m-18-standalone-think-1 (trailing sequential thinking m-18 + m-19 merged as standalone thinking!)
        XCTAssertEqual(
            assembledUuids,
            [
                "m-01-meta",
                "m-02-user",
                "m-04-resp",
                "m-04b-user",
                "m-04c-plan",
                "m-09b-user",
                "m-10-skill-tu",
                "m-13-tu-after-skill",
                "m-17-final-assistant",
                "m-18-standalone-think-1",
            ]
        )

        // 4. Parent-linked thinking (`m-04-resp:think:1`, `:2` at identical timestamp) & tool_calls rowid order.
        let m04 = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-04-resp" }))
        XCTAssertEqual(
            m04.thinking,
            "Parent-linked reasoning part 1.\n\nParent-linked reasoning part 2."
        )

        let m04c = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-04c-plan" }))
        // Tool calls MUST preserve insertion ORDER BY tc.rowid (Write, Bash, Edit, Read, Agent),
        // NEVER alphabetical idx_tc_session_name order (Agent, Bash, Edit, Read, Write)!
        XCTAssertEqual(
            m04c.toolCalls.map(\.id),
            ["tc-write-1", "tc-bash-2", "tc-edit-3", "tc-read-4", "tc-agent-5"]
        )
        XCTAssertEqual(
            m04c.toolCalls.map(\.name),
            ["Write", "Bash", "Edit", "Read", "Agent"]
        )
        XCTAssertEqual(m04c.toolCalls.count, 5)
        guard m04c.toolCalls.count == 5 else { return }

        // 5. Verify tool presentation: Bash is_error=1, Edit +/- diff lines, Read tab-gutter strip, Agent subagent ref.
        let bashCall = m04c.toolCalls[1]
        XCTAssertEqual(bashCall.displayKind, "command")
        XCTAssertEqual(bashCall.command, "swift test --parallel")
        XCTAssertTrue(bashCall.isError, "is_error = 1 must propagate to AssembledToolCall.isError")
        XCTAssertTrue(bashCall.resultText.contains("Exit code 1"))

        let editCall = m04c.toolCalls[2]
        XCTAssertEqual(editCall.displayKind, "diff")
        XCTAssertEqual(editCall.diffStats, "+2 -2")
        let delLines = editCall.diffLines.filter { $0.kind == "del" }.map(\.text)
        let addLines = editCall.diffLines.filter { $0.kind == "add" }.map(\.text)
        XCTAssertEqual(delLines, ["- let mode = \"rw\"", "- let cache = 0"])
        XCTAssertEqual(addLines, ["+ let mode = \"ro\"", "+ let cache = -16384"])

        let readCall = m04c.toolCalls[3]
        XCTAssertEqual(readCall.displayKind, "read")
        XCTAssertTrue(readCall.resultRaw.contains("1\tlet mode"))
        XCTAssertFalse(readCall.resultText.contains("1\t"), "Leading numbered gutter should be stripped in pretty resultText")

        let agentCall = m04c.toolCalls[4]
        XCTAssertEqual(agentCall.subagent?.agentId, "sub-1")
        XCTAssertEqual(agentCall.subagent?.agentType, "verifier")
        XCTAssertEqual(agentCall.subagent?.totalTokens, 390)

        // 6. Skill tool call (`presentation = 'skill'`) attaches SKILL.md and stops consecutive tool_use merging.
        let skillMsg = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-10-skill-tu" }))
        XCTAssertEqual(skillMsg.toolCalls.map(\.id), ["tc-skill-6"])
        XCTAssertEqual(skillMsg.toolCalls.first?.presentation, .skill)
        XCTAssertEqual(skillMsg.skillMd, "# Adapter Review Skill\n\nVerify ADR-0007 conformance.")

        // 7. Non-skill consecutive tool_use run merges m-13-tu-after-skill + m-14-tu-workflow & attaches workflow.
        let wfMsg = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-13-tu-after-skill" }))
        XCTAssertEqual(wfMsg.toolCalls.map(\.id), ["tc-read-7", "tc-workflow-8"])
        XCTAssertEqual(wfMsg.text, "Running verification workflow")
        let attachedWf = try XCTUnwrap(wfMsg.toolCalls.last?.workflow)
        XCTAssertEqual(attachedWf.runId, "wf-run-1")
        XCTAssertEqual(attachedWf.workflowName, "verify-all")
        XCTAssertEqual(attachedWf.agentCount, 3)
        XCTAssertEqual(attachedWf.agents.map(\.agentId), ["sub-1", "wf-agent-2", "wf-agent-3"])

        // 8. Sequential thinking run merges onto m-17-final-assistant; trailing thinking becomes standalone.
        let finalAsst = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-17-final-assistant" }))
        XCTAssertEqual(finalAsst.thinking, "Sequential thought step A.\n\nSequential thought step B.")
        let trailingThink = try XCTUnwrap(detail.messages.first(where: { $0.uuid == "m-18-standalone-think-1" }))
        XCTAssertEqual(trailingThink.contentType, "thinking")
        XCTAssertEqual(trailingThink.text, "Trailing standalone thought 1.\n\nTrailing standalone thought 2.")

        // 9. Verify TimelineItem classification (meta, message, skill, workflow + workflow-tools, thinking).
        XCTAssertEqual(
            detail.items.map(\.kind),
            [
                "meta",
                "message",
                "message",
                "message",
                "message",
                "message",
                "skill",
                "workflow",
                "workflow-tools",
                "message",
                "thinking",
            ]
        )
        let metaItem = try XCTUnwrap(detail.items.first(where: { $0.kind == "meta" }))
        XCTAssertFalse(metaItem.preview.contains("<system-reminder>"), "Meta preview strips XML/HTML tags")

        let skillItem = try XCTUnwrap(detail.items.first(where: { $0.kind == "skill" }))
        XCTAssertEqual(skillItem.skillName, "adapter-review")
        XCTAssertEqual(skillItem.skillArgs, "--strict")
        XCTAssertEqual(skillItem.skillMd, "# Adapter Review Skill\n\nVerify ADR-0007 conformance.")

        let workflowItem = try XCTUnwrap(detail.items.first(where: { $0.kind == "workflow" }))
        XCTAssertEqual(workflowItem.workflowName, "verify-all")
        let workflowToolsItem = try XCTUnwrap(detail.items.first(where: { $0.kind == "workflow-tools" }))
        XCTAssertEqual(workflowToolsItem.toolCalls.map(\.id), ["tc-read-7"])
        // Unphased workflow agent maps nil phase -> "Other" in BridgeValue payload.
        let wfAgentsBridge = try XCTUnwrap(workflowItem.toBridgeValue()["workflowAgents"]?.asList)
        XCTAssertEqual(wfAgentsBridge.map { $0["phase"]?.asString ?? "" }, ["Gather", "Verify", "Other"])

        // 10. Child-agent first-class session (`agent_id == session_id`) retains its main timeline messages!
        let childDetail = try XCTUnwrap(try db.loadSessionDetail(sessionId: "sess-child-agent"))
        XCTAssertEqual(childDetail.startedBy, "agent")
        XCTAssertEqual(childDetail.messages.map(\.uuid), ["m-child-1", "m-child-2"])
        XCTAssertEqual(childDetail.items.count, 2)
    }

    func testSubagentDrilldownAndWorkflowAgentDuplicateRowMerge() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-subagent-drilldown")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        let subDetail = try XCTUnwrap(
            try db.loadSubagentDetail(sessionId: "sess-claude-rich", agentId: "sub-1")
        )
        XCTAssertTrue(subDetail.isSubagent)
        XCTAssertEqual(subDetail.parentSessionId, "sess-claude-rich")
        XCTAssertEqual(subDetail.agentId, "sub-1")
        XCTAssertTrue(subDetail.agentDescription.contains("Audit WAL pragmas"))
        XCTAssertEqual(subDetail.messages.map(\.uuid), ["m-sub1-user", "m-sub1-asst"])
        // Verify subagent tool_calls also honor ORDER BY tc.rowid (Write before Bash)!
        XCTAssertEqual(
            subDetail.messages[1].toolCalls.map(\.name),
            ["Write", "Bash"]
        )

        // Direct assembler test: duplicate workflow_agents rows for the same agent_id merge non-nil fields.
        let mergedWfDetail = SessionDetailAssembler.assemble(
            session: SessionRowInput(id: "s-wf", title: "WF Dedup", source: "kimi"),
            messages: [
                MessageRowInput(
                    uuid: "m-wf",
                    sessionId: "s-wf",
                    type: "assistant",
                    timestamp: "2026-12-17T10:00:00.000Z",
                    contentType: "tool_use",
                    visibility: "visible"
                ),
            ],
            toolCalls: [
                ToolCallRowInput(
                    id: "tc-wf",
                    messageUuid: "m-wf",
                    sessionId: "s-wf",
                    name: "Workflow",
                    inputJson: #"{"workflow":"dedup-test"}"#
                ),
            ],
            workflows: [
                WorkflowRowInput(
                    runId: "run-dedup",
                    sessionId: "s-wf",
                    parentToolUseId: "tc-wf",
                    agentCount: nil,
                    status: "completed",
                    workflowName: "dedup-test"
                ),
            ],
            workflowAgents: [
                WorkflowAgentRowInput(
                    agentId: "agent-dup",
                    runId: "run-dedup",
                    sessionId: "s-wf",
                    phase: "Gather",
                    label: "scanner",
                    state: "running",
                    durationMs: nil,
                    tokens: nil
                ),
                WorkflowAgentRowInput(
                    agentId: "agent-dup",
                    runId: "run-dedup",
                    sessionId: "s-wf",
                    phase: nil, // Must NOT overwrite earlier non-nil "Gather"!
                    label: nil,
                    state: "completed", // Overwrites "running"
                    durationMs: 1450,
                    tokens: 920
                ),
            ]
        )

        XCTAssertEqual(mergedWfDetail.workflows.count, 1)
        let wf = mergedWfDetail.workflows[0]
        XCTAssertEqual(wf.agentCount, 1)
        XCTAssertEqual(wf.agents.count, 1)
        XCTAssertEqual(wf.agents[0].agentId, "agent-dup")
        XCTAssertEqual(wf.agents[0].phase, "Gather")
        XCTAssertEqual(wf.agents[0].label, "scanner")
        XCTAssertEqual(wf.agents[0].state, "completed")
        XCTAssertEqual(wf.agents[0].tokens, 920)
        XCTAssertEqual(wf.agents[0].durationMs, 1450)
    }

    func testProviderBlindnessAcrossFiveSourcesIncludingUnknownFutureAgent() {
        let providers = ["claude", "codex", "pi", "kimi", "unknown-future-agent"]

        func buildForSource(_ source: String) -> AssembledSessionDetail {
            SessionDetailAssembler.assemble(
                session: SessionRowInput(
                    id: "sess-blind",
                    title: "Provider Blindness Check",
                    project: "obelisk",
                    projectPath: "/workspace/obelisk",
                    startedAt: "2026-12-17T10:00:00.000Z",
                    endedAt: "2026-12-17T10:05:00.000Z",
                    source: source
                ),
                messages: [
                    MessageRowInput(
                        uuid: "m1",
                        sessionId: "sess-blind",
                        type: "user",
                        timestamp: "2026-12-17T10:00:01.000Z",
                        text: "<system-reminder>Raw text tag without is_meta must NOT become meta</system-reminder>",
                        contentType: "text",
                        isMeta: 0,
                        visibility: "visible",
                        source: source
                    ),
                    MessageRowInput(
                        uuid: "m2",
                        sessionId: "sess-blind",
                        type: "assistant",
                        timestamp: "2026-12-17T10:00:02.000Z",
                        text: "Applying edit across providers.",
                        contentType: "text",
                        isMeta: 0,
                        visibility: "visible",
                        source: source
                    ),
                    MessageRowInput(
                        uuid: "m2:think:0",
                        sessionId: "sess-blind",
                        type: "assistant",
                        parentUuid: "m2",
                        timestamp: "2026-12-17T10:00:02.000Z",
                        text: "Canonical parent-linked thought.",
                        contentType: "thinking",
                        isMeta: 0,
                        visibility: "visible",
                        source: source
                    ),
                    MessageRowInput(
                        uuid: "m3",
                        sessionId: "sess-blind",
                        type: "assistant",
                        timestamp: "2026-12-17T10:00:03.000Z",
                        text: nil,
                        contentType: "tool_use",
                        isMeta: 0,
                        visibility: "visible",
                        source: source
                    ),
                    MessageRowInput(
                        uuid: "m4",
                        sessionId: "sess-blind",
                        type: "user",
                        timestamp: "2026-12-17T10:00:04.000Z",
                        text: "",
                        contentType: "tool_result",
                        isMeta: 0,
                        visibility: "visible",
                        source: source
                    ),
                ],
                toolCalls: [
                    ToolCallRowInput(
                        id: "tc1",
                        messageUuid: "m3",
                        sessionId: "sess-blind",
                        name: "Edit",
                        presentation: "default",
                        inputJson: #"{"file_path":"a.swift","old_string":"let a = 1","new_string":"let a = 2"}"#
                    ),
                ],
                toolResults: [
                    ToolResultRowInput(
                        toolUseId: "tc1",
                        messageUuid: "m4",
                        sessionId: "sess-blind",
                        content: "Edited a.swift",
                        isError: 0
                    ),
                ]
            )
        }

        let baseline = buildForSource(providers[0])
        // Also verify ADR-0007 rule: raw `<system-reminder>` text with is_meta=0 is NOT heuristically turned into meta!
        XCTAssertEqual(baseline.items.first?.kind, "message")
        XCTAssertFalse(baseline.items.first?.isMeta ?? true)

        for provider in providers.dropFirst() {
            let candidate = buildForSource(provider)
            XCTAssertEqual(
                candidate.messages,
                baseline.messages,
                "Assembled messages differed for provider '\(provider)' — violates ADR-0007 provider-blindness!"
            )
            XCTAssertEqual(
                candidate.items,
                baseline.items,
                "Assembled timeline items differed for provider '\(provider)' — violates ADR-0007 provider-blindness!"
            )
            XCTAssertEqual(candidate.workflows, baseline.workflows)
        }
    }

    func testDifferentialParityAgainstUpstreamNodeCoreSessionDetailTs() throws {
        let repoRoot = SeededDatabaseFixture.repositoryRootURL()
        let sessionDetailTsURL = repoRoot
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("src")
            .appendingPathComponent("session-detail.ts")
        guard FileManager.default.fileExists(atPath: sessionDetailTsURL.path),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/env")
        else {
            throw XCTSkip("Node or upstream session-detail.ts not available in environment")
        }

        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-node-differential")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        let nodeScript = #"""
        import { DatabaseSync } from 'node:sqlite';
        import { pathToFileURL } from 'node:url';

        const [dbPath, tsPath, sessionId] = process.argv.slice(1);
        const { assembleSessionDetail } = await import(pathToFileURL(tsPath).href);
        const db = new DatabaseSync(dbPath, { readOnly: true });

        const session = db.prepare(`
          SELECT id, title, project, project_path, started_at, ended_at, git_branch,
                 version, message_count, jsonl_path, source
          FROM sessions WHERE id = ?
        `).get(sessionId) ?? null;

        const messages = db.prepare(`
          SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text, m.model,
                 m.is_sidechain, m.agent_id, m.input_tokens, m.output_tokens, m.cwd, m.skill, m.turn_duration_ms,
                 m.content_type, m.is_meta, m.visibility, m.source
          FROM messages m
          WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            AND COALESCE(m.visibility, 'visible') = 'visible'
          ORDER BY m.timestamp, m.uuid
        `).all(sessionId);

        const toolCalls = db.prepare(`
          SELECT tc.* FROM messages m
          CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
          WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            AND COALESCE(m.visibility, 'visible') = 'visible'
            AND tc.session_id = ?
          ORDER BY tc.rowid
        `).all(sessionId, sessionId);

        const toolResults = db.prepare(`
          SELECT tr.* FROM messages m
          CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
          WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            AND COALESCE(m.visibility, 'visible') = 'visible'
            AND tr.session_id = ?
        `).all(sessionId, sessionId);

        const subagents = db.prepare(`SELECT * FROM subagents WHERE session_id = ?`).all(sessionId);
        const workflows = db.prepare(`SELECT * FROM workflows WHERE session_id = ?`).all(sessionId);
        for (const wf of workflows) {
          wf.agents = db.prepare(`SELECT * FROM workflow_agents WHERE run_id = ?`).all(wf.run_id);
        }
        const summaries = db.prepare(`
          SELECT * FROM summaries
          WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible'
        `).all(sessionId);

        db.close();

        const detail = assembleSessionDetail({
          session,
          messages,
          toolCalls,
          toolResults,
          subagents,
          workflows,
          summaries,
        });
        process.stdout.write(JSON.stringify(detail));
        """#

        for sessionId in ["sess-claude-rich", "sess-child-agent"] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.currentDirectoryURL = tempDir
            process.arguments = [
                "node",
                "--no-warnings",
                "--input-type=module",
                "-e",
                nodeScript,
                corpus.dbPath,
                sessionDetailTsURL.path,
                sessionId,
            ]
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()
            let stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let stderrText = String(decoding: stderrData, as: UTF8.self)
            XCTAssertEqual(process.terminationStatus, 0, "Node differential check failed: \(stderrText)")

            let upstreamJSON = try BridgeValue.fromJSONData(stdoutData)
            let swiftDetail = try XCTUnwrap(try db.loadSessionDetail(sessionId: sessionId))

            let tsMessages = try XCTUnwrap(upstreamJSON["messages"]?.asList)
            XCTAssertEqual(
                swiftDetail.messages.count,
                tsMessages.count,
                "Assembled message count mismatch vs upstream session-detail.ts for \(sessionId)"
            )

            for (idx, swiftMsg) in swiftDetail.messages.enumerated() {
                let tsMsg = tsMessages[idx]
                XCTAssertEqual(swiftMsg.uuid, tsMsg["uuid"]?.asString, "UUID mismatch at index \(idx)")
                XCTAssertEqual(swiftMsg.type, tsMsg["type"]?.asString ?? "", "Type mismatch at \(swiftMsg.uuid)")
                XCTAssertEqual(swiftMsg.contentType, tsMsg["content_type"]?.asString, "contentType mismatch at \(swiftMsg.uuid)")
                XCTAssertEqual(swiftMsg.isMeta, tsMsg["is_meta"]?.asInt, "isMeta mismatch at \(swiftMsg.uuid)")
                XCTAssertEqual(swiftMsg.text, tsMsg["text"]?.asString, "text mismatch at \(swiftMsg.uuid)")
                XCTAssertEqual(swiftMsg.thinking, tsMsg["_thinking"]?.asString, "_thinking mismatch at \(swiftMsg.uuid)")
                XCTAssertEqual(swiftMsg.skillMd, tsMsg["_skillMd"]?.asString, "_skillMd mismatch at \(swiftMsg.uuid)")

                let tsCalls = tsMsg["tool_calls"]?.asList ?? []
                XCTAssertEqual(
                    swiftMsg.toolCalls.count,
                    tsCalls.count,
                    "tool_calls count mismatch at \(swiftMsg.uuid)"
                )
                for (cIdx, swiftCall) in swiftMsg.toolCalls.enumerated() {
                    let tsCall = tsCalls[cIdx]
                    XCTAssertEqual(swiftCall.id, tsCall["id"]?.asString)
                    XCTAssertEqual(swiftCall.name, tsCall["name"]?.asString)
                    XCTAssertEqual(swiftCall.presentation.rawValue, tsCall["presentation"]?.asString)
                    XCTAssertEqual(swiftCall.inputJson, tsCall["input_json"]?.asString)
                    XCTAssertEqual(swiftCall.result?.content, tsCall["result"]?["content"]?.asString)
                    let tsIsError = (tsCall["result"]?["is_error"]?.asInt ?? 0) != 0
                    XCTAssertEqual(swiftCall.isError, tsIsError)
                    XCTAssertEqual(swiftCall.subagent?.agentId, tsCall["subagent"]?["agent_id"]?.asString)
                    XCTAssertEqual(swiftCall.workflow?.runId, tsCall["workflow"]?["run_id"]?.asString)
                }
            }

            let tsSummaries = try XCTUnwrap(upstreamJSON["summaries"]?.asList)
            XCTAssertEqual(swiftDetail.summaries.count, tsSummaries.count)
            for (sIdx, swiftSum) in swiftDetail.summaries.enumerated() {
                XCTAssertEqual(swiftSum.id, tsSummaries[sIdx]["id"]?.asString)
                XCTAssertEqual(swiftSum.content, tsSummaries[sIdx]["content"]?.asString)
                XCTAssertEqual(swiftSum.inputTokens, tsSummaries[sIdx]["input_tokens"]?.asInt)
                XCTAssertEqual(swiftSum.outputTokens, tsSummaries[sIdx]["output_tokens"]?.asInt)
            }

            let tsWorkflows = try XCTUnwrap(upstreamJSON["workflows"]?.asList)
            XCTAssertEqual(swiftDetail.workflows.count, tsWorkflows.count)
        }
    }
}
