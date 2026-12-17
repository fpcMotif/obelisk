// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

/// Canonical ADR-0007 Session Detail Assembler and Timeline Presenter.
///
/// Hard Invariant (ADR-0007):
/// - NEVER branches on `source` / provider name.
/// - NEVER parses raw message text (e.g. `<system-reminder>`) to infer provider semantics.
/// - Tool names are NEVER used in message merging or filtering control flow; they are only
///   inspected after assembly when building UI timeline presentation rows.
public enum SessionDetailAssembler {
    private static let truncationCharacterThreshold = 10_000
    private static let argPreviewPriorityKeys = [
        "file_path",
        "command",
        "path",
        "query",
        "description",
        "pattern",
        "url",
        "name",
        "title",
    ]

    public static func canonicalVisibility(_ raw: String?) -> CanonicalVisibility {
        CanonicalVisibility.normalize(raw)
    }

    public static func assemble(
        session: SessionRowInput? = nil,
        messages: [MessageRowInput] = [],
        toolCalls: [ToolCallRowInput] = [],
        toolResults: [ToolResultRowInput] = [],
        subagents: [SubagentRowInput] = [],
        workflows: [WorkflowRowInput] = [],
        workflowAgents: [WorkflowAgentRowInput] = [],
        summaries: [SummaryRowInput] = [],
        isSubagent: Bool = false,
        parentSessionId: String? = nil,
        agentId: String? = nil,
        agentDescription: String? = nil,
        parentSessionMeta: SessionRowInput? = nil
    ) -> AssembledSessionDetail {
        assemble(
            SessionDetailInput(
                session: session,
                messages: messages,
                toolCalls: toolCalls,
                toolResults: toolResults,
                subagents: subagents,
                workflows: workflows,
                workflowAgents: workflowAgents,
                summaries: summaries,
                isSubagent: isSubagent,
                parentSessionId: parentSessionId,
                agentId: agentId,
                agentDescription: agentDescription,
                parentSessionMeta: parentSessionMeta
            )
        )
    }

    public static func assemble(_ input: SessionDetailInput) -> AssembledSessionDetail {
        // 1. Canonical visibility filtering & row normalization for messages
        struct NormalizedMessage {
            var uuid: String
            var sessionId: String?
            var type: String
            var parentUuid: String?
            var timestamp: String?
            var text: String?
            var contentType: String?
            var isMeta: Int
            var model: String?
            var agentId: String?
            var inputTokens: Int?
            var outputTokens: Int?
            var cwd: String?
            var turnDurationMs: Int?
        }

        var visibleMessages: [NormalizedMessage] = []
        visibleMessages.reserveCapacity(input.messages.count)

        for row in input.messages {
            guard canonicalVisibility(row.visibility) == .visible else { continue }
            let effectiveType: String
            if let t = row.type, !t.isEmpty {
                effectiveType = t
            } else if let r = row.role, !r.isEmpty {
                effectiveType = r
            } else {
                effectiveType = ""
            }
            let isMetaFlag = (row.isMeta != nil && row.isMeta != 0) ? 1 : 0
            let keptParentUuid = (row.contentType == "thinking") ? row.parentUuid : nil

            visibleMessages.append(
                NormalizedMessage(
                    uuid: row.uuid,
                    sessionId: row.sessionId,
                    type: effectiveType,
                    parentUuid: keptParentUuid,
                    timestamp: row.timestamp,
                    text: row.text,
                    contentType: row.contentType,
                    isMeta: isMetaFlag,
                    model: row.model,
                    agentId: row.agentId,
                    inputTokens: row.inputTokens,
                    outputTokens: row.outputTokens,
                    cwd: row.cwd,
                    turnDurationMs: row.turnDurationMs
                )
            )
        }

        // 2. Summaries visibility gate
        var assembledSummaries: [AssembledSummary] = []
        for summary in input.summaries {
            guard canonicalVisibility(summary.visibility) == .visible else { continue }
            assembledSummaries.append(
                AssembledSummary(
                    id: summary.id,
                    timestamp: summary.timestamp,
                    source: summary.source,
                    content: summary.content ?? "",
                    inputTokens: summary.inputTokens,
                    outputTokens: summary.outputTokens
                )
            )
        }

        // 3. Workflow & workflow_agents deduplication/merge by agent_id
        var agentOrder: [String] = []
        var mergedAgentsById: [String: WorkflowAgentRowInput] = [:]

        func mergeWorkflowAgent(_ incoming: WorkflowAgentRowInput, fallbackRunId: String?, fallbackSessionId: String?) {
            let normalizedRunId = incoming.runId ?? fallbackRunId
            let normalizedSessionId = incoming.sessionId ?? fallbackSessionId
            if var existing = mergedAgentsById[incoming.agentId] {
                if let normalizedRunId { existing.runId = normalizedRunId }
                if let normalizedSessionId { existing.sessionId = normalizedSessionId }
                if let v = incoming.agentType { existing.agentType = v }
                if let v = incoming.description { existing.description = v }
                if let v = incoming.phase { existing.phase = v }
                if let v = incoming.label { existing.label = v }
                if let v = incoming.model { existing.model = v }
                if let v = incoming.state { existing.state = v }
                if let v = incoming.durationMs { existing.durationMs = v }
                if let v = incoming.tokens { existing.tokens = v }
                if let v = incoming.toolCalls { existing.toolCalls = v }
                mergedAgentsById[incoming.agentId] = existing
            } else {
                var copy = incoming
                copy.runId = normalizedRunId
                copy.sessionId = normalizedSessionId
                agentOrder.append(copy.agentId)
                mergedAgentsById[copy.agentId] = copy
            }
        }

        for wf in input.workflows {
            for nested in wf.agents ?? [] {
                mergeWorkflowAgent(nested, fallbackRunId: wf.runId, fallbackSessionId: wf.sessionId)
            }
        }
        for flatAgent in input.workflowAgents {
            mergeWorkflowAgent(flatAgent, fallbackRunId: flatAgent.runId, fallbackSessionId: flatAgent.sessionId)
        }

        let orderedMergedAgents = agentOrder.compactMap { mergedAgentsById[$0] }
        let assembledWorkflows: [AssembledWorkflow] = input.workflows.map { wf in
            let matchingAgents = orderedMergedAgents
                .filter { $0.runId == wf.runId }
                .map { agent in
                    AssembledWorkflowAgent(
                        agentId: agent.agentId,
                        phase: agent.phase,
                        label: agent.label,
                        state: agent.state,
                        tokens: agent.tokens,
                        durationMs: agent.durationMs
                    )
                }
            let effectiveCount: Int
            if let explicitCount = wf.agentCount, explicitCount > 0 {
                effectiveCount = explicitCount
            } else if !matchingAgents.isEmpty {
                effectiveCount = matchingAgents.count
            } else {
                effectiveCount = wf.agentCount ?? 0
            }
            return AssembledWorkflow(
                runId: wf.runId,
                parentToolUseId: wf.parentToolUseId,
                workflowName: wf.workflowName,
                status: wf.status,
                durationMs: wf.durationMs,
                totalTokens: wf.totalTokens,
                agentCount: effectiveCount,
                agents: matchingAgents
            )
        }

        // 4. Scope filtering & deterministic sort ((timestamp ?? ""), uuid)
        var detailMessages: [NormalizedMessage]
        if input.session != nil && !input.isSubagent {
            detailMessages = visibleMessages.filter { row in
                row.agentId == nil || row.agentId == row.sessionId
            }
        } else {
            detailMessages = visibleMessages
        }

        detailMessages.sort { left, right in
            let leftTs = left.timestamp ?? ""
            let rightTs = right.timestamp ?? ""
            if leftTs != rightTs {
                return leftTs < rightTs
            }
            return left.uuid < right.uuid
        }

        // 5. Tool call, result, subagent, and workflow attachment
        let visibleMessageUuids = Set(detailMessages.map(\.uuid))
        let visibleToolCalls = input.toolCalls.filter { visibleMessageUuids.contains($0.messageUuid) }
        let visibleToolResults = input.toolResults.filter { visibleMessageUuids.contains($0.messageUuid) }
        let visibleCallIds = Set(visibleToolCalls.map(\.id))

        let attachedResultMessageUuids = Set(
            visibleToolResults
                .filter { visibleCallIds.contains($0.toolUseId) }
                .map(\.messageUuid)
        )

        func omitToolResultMessage(_ msg: AssembledMessage) -> Bool {
            msg.contentType == "tool_result"
                && (attachedResultMessageUuids.contains(msg.uuid) || (msg.text ?? "").isEmpty)
        }

        var resultsByCallId: [String: AssembledToolResult] = [:]
        for tr in visibleToolResults {
            resultsByCallId[tr.toolUseId] = AssembledToolResult(
                toolUseId: tr.toolUseId,
                messageUuid: tr.messageUuid,
                sessionId: tr.sessionId ?? "",
                content: tr.content ?? "",
                filePath: tr.filePath,
                isError: (tr.isError != nil && tr.isError != 0)
            )
        }

        var subagentsByCallId: [String: AssembledSubagentRef] = [:]
        for sa in input.subagents {
            if let parentId = sa.parentToolUseId, !parentId.isEmpty {
                subagentsByCallId[parentId] = AssembledSubagentRef(
                    agentId: sa.agentId,
                    agentType: sa.agentType,
                    description: sa.description,
                    durationMs: sa.durationMs,
                    totalTokens: sa.totalTokens
                )
            }
        }

        var workflowsByCallId: [String: AssembledWorkflow] = [:]
        for wf in assembledWorkflows {
            if let parentId = wf.parentToolUseId, !parentId.isEmpty {
                workflowsByCallId[parentId] = wf
            }
        }

        var callsByMessageUuid: [String: [AssembledToolCall]] = [:]
        for tc in visibleToolCalls {
            let presentation = ToolPresentation.normalize(tc.presentation)
            let result = resultsByCallId[tc.id]
            let subagent = subagentsByCallId[tc.id]
            let workflow = workflowsByCallId[tc.id]
            let builtCall = buildPresentedToolCall(
                tc: tc,
                presentation: presentation,
                result: result,
                subagent: subagent,
                workflow: workflow
            )
            callsByMessageUuid[tc.messageUuid, default: []].append(builtCall)
        }

        var raw: [AssembledMessage] = detailMessages.map { msg in
            AssembledMessage(
                uuid: msg.uuid,
                sessionId: msg.sessionId,
                type: msg.type,
                parentUuid: msg.parentUuid,
                timestamp: msg.timestamp,
                text: msg.text,
                contentType: msg.contentType,
                isMeta: msg.isMeta,
                model: msg.model,
                cwd: msg.cwd,
                inputTokens: msg.inputTokens,
                outputTokens: msg.outputTokens,
                turnDurationMs: msg.turnDurationMs,
                toolCalls: callsByMessageUuid[msg.uuid] ?? []
            )
        }

        // 6. Pre-pass: parent-linked `<parent>:think*` attachment
        var indexByUuid: [String: Int] = [:]
        indexByUuid.reserveCapacity(raw.count)
        for (idx, msg) in raw.enumerated() {
            indexByUuid[msg.uuid] = idx
        }

        var attachedThinking = Set<String>()
        for idx in raw.indices {
            let message = raw[idx]
            guard message.type == "assistant", message.contentType == "thinking" else { continue }
            guard let parentUuid = message.parentUuid,
                  let parentIndex = indexByUuid[parentUuid]
            else {
                continue
            }
            let parent = raw[parentIndex]
            guard parent.type == "assistant",
                  parent.contentType != "thinking",
                  message.uuid.hasPrefix("\(parent.uuid):think")
            else {
                continue
            }
            let addition = message.text ?? ""
            if let existing = raw[parentIndex].thinking, !existing.isEmpty {
                raw[parentIndex].thinking = "\(existing)\n\n\(addition)"
            } else {
                raw[parentIndex].thinking = addition
            }
            attachedThinking.insert(message.uuid)
        }

        // 7. Main sequential merge pass
        var output: [AssembledMessage] = []
        output.reserveCapacity(raw.count)

        var index = 0
        while index < raw.count {
            let message = raw[index]
            if attachedThinking.contains(message.uuid) {
                index += 1
                continue
            }
            if omitToolResultMessage(message) {
                index += 1
                continue
            }

            if message.type == "assistant" && message.contentType == "thinking" {
                var thinkingParts: [String] = [message.text ?? ""]
                var nextIndex = index + 1
                while nextIndex < raw.count
                    && raw[nextIndex].type == "assistant"
                    && raw[nextIndex].contentType == "thinking"
                {
                    thinkingParts.append(raw[nextIndex].text ?? "")
                    nextIndex += 1
                }
                let joinedThinking = thinkingParts.joined(separator: "\n\n")
                if nextIndex < raw.count
                    && raw[nextIndex].type == "assistant"
                    && raw[nextIndex].contentType != "thinking"
                {
                    raw[nextIndex].thinking = joinedThinking
                    index = nextIndex
                    continue
                }
                var standalone = message
                standalone.text = joinedThinking
                standalone.contentType = "thinking"
                output.append(standalone)
                index = nextIndex
                continue
            }

            if message.type == "assistant" && message.contentType == "tool_use" {
                var merged = message
                let skillOnly = (merged.toolCalls.count == 1 && merged.toolCalls[0].presentation == .skill)
                var nextIndex = index + 1
                while nextIndex < raw.count {
                    let next = raw[nextIndex]
                    if omitToolResultMessage(next) {
                        nextIndex += 1
                        continue
                    }
                    if next.contentType == "skill_instructions", let skillText = next.text, !skillText.isEmpty {
                        merged.skillMd = skillText
                        nextIndex += 1
                        continue
                    }
                    if !skillOnly && next.type == "assistant" && next.contentType == "tool_use" {
                        merged.toolCalls.append(contentsOf: next.toolCalls)
                        if let nextText = next.text, !nextText.isEmpty, (merged.text ?? "").isEmpty {
                            merged.text = nextText
                        }
                        nextIndex += 1
                        continue
                    }
                    break
                }
                output.append(merged)
                index = nextIndex
                continue
            }

            var assembled = message
            if message.type == "assistant"
                && message.contentType != "tool_use"
                && message.contentType != "thinking"
            {
                var nextIndex = index + 1
                while nextIndex < raw.count {
                    let next = raw[nextIndex]
                    if omitToolResultMessage(next) {
                        nextIndex += 1
                        continue
                    }
                    if next.type == "assistant" && next.contentType == "tool_use" {
                        assembled.toolCalls.append(contentsOf: next.toolCalls)
                        nextIndex += 1
                        continue
                    }
                    break
                }
                output.append(assembled)
                index = nextIndex
                continue
            }

            output.append(assembled)
            index += 1
        }

        // 8. Build Timeline Items & Aggregate Session Header Stats
        let timelineItems = buildTimelineItems(from: output)

        var totalIn = 0
        var totalOut = 0
        for msg in visibleMessages {
            totalIn += msg.inputTokens ?? 0
            totalOut += msg.outputTokens ?? 0
        }
        for sum in assembledSummaries {
            totalIn += sum.inputTokens ?? 0
            totalOut += sum.outputTokens ?? 0
        }

        let metaSession = input.session ?? input.parentSessionMeta
        let sessionId = input.session?.id ?? input.parentSessionId ?? input.messages.first?.sessionId ?? ""
        let rawTitle = metaSession?.title ?? ""
        let displayTitle: String
        if input.isSubagent {
            let aid = input.agentId ?? "subagent"
            displayTitle = rawTitle.isEmpty ? "Subagent \(aid)" : rawTitle
        } else {
            displayTitle = rawTitle.isEmpty ? "(untitled)" : rawTitle
        }

        let projSlug = metaSession?.project
        let projPath = metaSession?.projectPath ?? ""
        let projLabel = ObeliskFormatting.formatProjectLabel(
            slug: (projSlug?.isEmpty == false) ? projSlug : nil,
            projectPath: projPath.isEmpty ? nil : projPath
        )
        let sourceInfo = ObeliskPaths.sourceDisplayInfo(for: metaSession?.source)
        let startStr = metaSession?.startedAt ?? detailMessages.first?.timestamp ?? ""
        let endStr = metaSession?.endedAt ?? detailMessages.last?.timestamp ?? ""
        let effectiveTime = endStr.isEmpty ? startStr : endStr

        return AssembledSessionDetail(
            session: input.session,
            id: sessionId,
            title: displayTitle,
            projectLabel: projLabel,
            projectPath: projPath,
            source: sourceInfo.id,
            sourceBadge: sourceInfo.badge,
            sourceColor: sourceInfo.color,
            gitBranch: metaSession?.gitBranch ?? "",
            version: metaSession?.version ?? "",
            startedAt: startStr,
            endedAt: endStr,
            updatedLabel: ObeliskFormatting.formatUpdatedLabel(effectiveTime),
            jsonlPath: metaSession?.jsonlPath ?? "",
            startedBy: metaSession?.startedBy ?? "",
            isSubagent: input.isSubagent,
            parentSessionId: input.parentSessionId ?? (input.isSubagent ? sessionId : ""),
            agentId: input.agentId ?? "",
            agentDescription: input.agentDescription ?? "",
            totalInputTokens: totalIn,
            totalOutputTokens: totalOut,
            visibleItemCount: timelineItems.count,
            messages: output,
            workflows: assembledWorkflows,
            summaries: assembledSummaries,
            items: timelineItems
        )
    }

    // MARK: - Timeline Item Classification (#3 Section 4.4)

    public static func buildTimelineItems(from messages: [AssembledMessage]) -> [TimelineItem] {
        var items: [TimelineItem] = []
        items.reserveCapacity(messages.count)

        for (idx, message) in messages.enumerated() {
            let messageUuid = message.uuid.isEmpty ? "message-\(idx)" : message.uuid
            let isUser = message.type == "user"
            let roleLabel = isUser ? "You" : (message.isMeta == 1 ? "System" : "Assistant")
            let ts = message.timestamp ?? ""
            let timeLabel = ObeliskFormatting.formatTimeLabel(ts)
            let model = message.model ?? ""
            let cwd = message.cwd ?? ""
            let rawText = message.text ?? ""
            let thinkingText = message.thinking ?? ""
            let hasThinking = !thinkingText.isEmpty
            let isTruncated = rawText.count >= truncationCharacterThreshold
            let inTokens = message.inputTokens ?? 0
            let outTokens = message.outputTokens ?? 0
            let durationLabel = ObeliskFormatting.formatDurationMs(message.turnDurationMs)

            // 1. Meta disclosure row
            if message.isMeta == 1 {
                let strippedPreview = stripMarkupTagsForPreview(rawText)
                items.append(
                    TimelineItem(
                        id: "meta:\(messageUuid)",
                        messageUuid: messageUuid,
                        kind: "meta",
                        role: "System",
                        isUser: false,
                        isMeta: true,
                        timestamp: ts,
                        timeLabel: timeLabel,
                        model: model,
                        cwd: cwd,
                        text: rawText,
                        preview: strippedPreview,
                        thinking: thinkingText,
                        hasThinking: hasThinking,
                        isTruncated: isTruncated,
                        inputTokens: inTokens,
                        outputTokens: outTokens,
                        durationLabel: durationLabel,
                        skillName: "",
                        skillArgs: "",
                        skillMd: "",
                        workflowName: "",
                        workflowStatus: "",
                        workflowDurationLabel: "",
                        workflowAgentCount: 0,
                        workflowAgents: [],
                        toolCalls: message.toolCalls
                    )
                )
                continue
            }

            // 2. Workflow card (+ optional workflow-tools sibling row)
            if !isUser,
               let wfIndex = message.toolCalls.firstIndex(where: { $0.name == "Workflow" && $0.workflow != nil }),
               let wf = message.toolCalls[wfIndex].workflow
            {
                items.append(
                    TimelineItem(
                        id: "workflow:\(messageUuid)",
                        messageUuid: messageUuid,
                        kind: "workflow",
                        role: roleLabel,
                        isUser: false,
                        isMeta: false,
                        timestamp: ts,
                        timeLabel: timeLabel,
                        model: model,
                        cwd: cwd,
                        text: rawText,
                        preview: String(rawText.prefix(80)),
                        thinking: thinkingText,
                        hasThinking: hasThinking,
                        isTruncated: isTruncated,
                        inputTokens: inTokens,
                        outputTokens: outTokens,
                        durationLabel: durationLabel,
                        skillName: "",
                        skillArgs: "",
                        skillMd: "",
                        workflowName: wf.workflowName ?? "Workflow",
                        workflowStatus: wf.status ?? "complete",
                        workflowDurationLabel: ObeliskFormatting.formatDurationMs(wf.durationMs),
                        workflowAgentCount: wf.agentCount,
                        workflowAgents: wf.agents,
                        toolCalls: [message.toolCalls[wfIndex]]
                    )
                )

                var remainingCalls = message.toolCalls
                remainingCalls.remove(at: wfIndex)
                if !remainingCalls.isEmpty {
                    items.append(
                        TimelineItem(
                            id: "workflow-tools:\(messageUuid)",
                            messageUuid: messageUuid,
                            kind: "workflow-tools",
                            role: roleLabel,
                            isUser: false,
                            isMeta: false,
                            timestamp: ts,
                            timeLabel: timeLabel,
                            model: model,
                            cwd: cwd,
                            text: "",
                            preview: "",
                            thinking: "",
                            hasThinking: false,
                            isTruncated: false,
                            inputTokens: 0,
                            outputTokens: 0,
                            durationLabel: "",
                            skillName: "",
                            skillArgs: "",
                            skillMd: "",
                            workflowName: "",
                            workflowStatus: "",
                            workflowDurationLabel: "",
                            workflowAgentCount: 0,
                            workflowAgents: [],
                            toolCalls: remainingCalls
                        )
                    )
                }
                continue
            }

            // 3. Standalone Skill card
            if message.type == "assistant"
                && message.toolCalls.count == 1
                && message.toolCalls[0].name == "Skill"
                && rawText.isEmpty
            {
                let call = message.toolCalls[0]
                let parsed = BridgeValue.fromJSONString(call.inputJson)?.asRecord
                let skillName = parsed?["skill"]?.asString ?? parsed?["name"]?.asString ?? call.argPreview
                let skillArgs = parsed?["args"]?.asString ?? ""
                items.append(
                    TimelineItem(
                        id: "skill:\(messageUuid)",
                        messageUuid: messageUuid,
                        kind: "skill",
                        role: roleLabel,
                        isUser: false,
                        isMeta: false,
                        timestamp: ts,
                        timeLabel: timeLabel,
                        model: model,
                        cwd: cwd,
                        text: "",
                        preview: skillName,
                        thinking: thinkingText,
                        hasThinking: hasThinking,
                        isTruncated: false,
                        inputTokens: inTokens,
                        outputTokens: outTokens,
                        durationLabel: durationLabel,
                        skillName: skillName,
                        skillArgs: skillArgs,
                        skillMd: message.skillMd ?? "",
                        workflowName: "",
                        workflowStatus: "",
                        workflowDurationLabel: "",
                        workflowAgentCount: 0,
                        workflowAgents: [],
                        toolCalls: message.toolCalls
                    )
                )
                continue
            }

            // 4. Standalone Thinking disclosure row
            if message.type == "assistant" && message.contentType == "thinking" {
                let preview = String(
                    rawText
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .prefix(80)
                )
                items.append(
                    TimelineItem(
                        id: "thinking:\(messageUuid)",
                        messageUuid: messageUuid,
                        kind: "thinking",
                        role: "Assistant",
                        isUser: false,
                        isMeta: false,
                        timestamp: ts,
                        timeLabel: timeLabel,
                        model: model,
                        cwd: cwd,
                        text: rawText,
                        preview: preview,
                        thinking: rawText,
                        hasThinking: !rawText.isEmpty,
                        isTruncated: isTruncated,
                        inputTokens: inTokens,
                        outputTokens: outTokens,
                        durationLabel: durationLabel,
                        skillName: "",
                        skillArgs: "",
                        skillMd: "",
                        workflowName: "",
                        workflowStatus: "",
                        workflowDurationLabel: "",
                        workflowAgentCount: 0,
                        workflowAgents: [],
                        toolCalls: []
                    )
                )
                continue
            }

            // 5. Standard User / Assistant message row
            let displayBody = (rawText.isEmpty && message.toolCalls.isEmpty) ? "(no text content)" : rawText
            let preview = String(
                displayBody
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(80)
            )
            items.append(
                TimelineItem(
                    id: "message:\(messageUuid)",
                    messageUuid: messageUuid,
                    kind: "message",
                    role: roleLabel,
                    isUser: isUser,
                    isMeta: false,
                    timestamp: ts,
                    timeLabel: timeLabel,
                    model: model,
                    cwd: cwd,
                    text: displayBody,
                    preview: preview,
                    thinking: thinkingText,
                    hasThinking: hasThinking,
                    isTruncated: isTruncated,
                    inputTokens: inTokens,
                    outputTokens: outTokens,
                    durationLabel: durationLabel,
                    skillName: "",
                    skillArgs: "",
                    skillMd: message.skillMd ?? "",
                    workflowName: "",
                    workflowStatus: "",
                    workflowDurationLabel: "",
                    workflowAgentCount: 0,
                    workflowAgents: [],
                    toolCalls: message.toolCalls
                )
            )
        }

        return items
    }

    // MARK: - Tool Call Presentation & Line Diff Builder

    private static func buildPresentedToolCall(
        tc: ToolCallRowInput,
        presentation: ToolPresentation,
        result: AssembledToolResult?,
        subagent: AssembledSubagentRef?,
        workflow: AssembledWorkflow?
    ) -> AssembledToolCall {
        let rawInput = tc.inputJson ?? ""
        let parsed = BridgeValue.fromJSONString(rawInput)
        let record = parsed?.asRecord

        let inputRaw: String
        if let parsed, let pretty = try? parsed.toJSONString(prettyPrinted: true) {
            inputRaw = pretty
        } else {
            inputRaw = rawInput
        }

        let argPreview = computeArgPreview(rawInput: rawInput, parsed: parsed)
        let extractedFilePath = tc.filePath
            ?? record?["file_path"]?.asString
            ?? record?["path"]?.asString
            ?? result?.filePath

        let resultRaw = result?.content ?? ""
        let hasResult = result != nil
        let isError = result?.isError ?? false

        var displayKind = "default"
        var command = ""
        var inputPretty = inputRaw
        var resultText = resultRaw
        var diffStats = ""
        var diffText = ""
        var diffLines: [DiffLine] = []

        if tc.name == "Edit",
           let oldStr = record?["old_string"]?.asString,
           let newStr = record?["new_string"]?.asString
        {
            displayKind = "diff"
            let builtDiff = buildLineDiff(callId: tc.id, oldString: oldStr, newString: newStr)
            diffLines = builtDiff.lines
            diffStats = "+\(builtDiff.adds) -\(builtDiff.dels)"
            diffText = builtDiff.lines.map(\.text).joined(separator: "\n")
            inputPretty = diffText
        } else if tc.name == "Bash" {
            displayKind = "command"
            command = record?["command"]?.asString ?? ""
            if let desc = record?["description"]?.asString, !desc.isEmpty {
                inputPretty = "\(desc)\n$ \(command)"
            } else {
                inputPretty = "$ \(command)"
            }
        } else if tc.name == "exec" {
            displayKind = "command"
            command = parsed?.asString ?? record?["code"]?.asString ?? rawInput
            inputPretty = command
        } else if tc.name == "Write" {
            displayKind = "write"
            inputPretty = record?["content"]?.asString ?? inputRaw
        } else if tc.name == "Read" {
            displayKind = "read"
            inputPretty = extractedFilePath ?? argPreview
            resultText = stripLeadingNumberedGutterIfPresent(resultRaw)
        } else if tc.name == "Agent" || tc.name == "Task" {
            inputPretty = record?["prompt"]?.asString ?? record?["description"]?.asString ?? inputRaw
        }

        return AssembledToolCall(
            id: tc.id,
            name: tc.name,
            displayKind: displayKind,
            presentation: presentation,
            inputJson: rawInput,
            filePath: extractedFilePath,
            argPreview: argPreview,
            command: command,
            inputPretty: inputPretty,
            inputRaw: inputRaw,
            result: result,
            resultText: resultText,
            resultRaw: resultRaw,
            hasResult: hasResult,
            isError: isError,
            diffStats: diffStats,
            diffText: diffText,
            diffLines: diffLines,
            subagent: subagent,
            workflow: workflow
        )
    }

    public static func computeArgPreview(rawInput: String, parsed: BridgeValue? = nil) -> String {
        let value = parsed ?? BridgeValue.fromJSONString(rawInput)
        if let str = value?.asString {
            return String(str.prefix(90))
        }
        if let dict = value?.asRecord {
            for key in argPreviewPriorityKeys {
                if let candidate = dict[key]?.asString, !candidate.isEmpty {
                    return String(candidate.prefix(90))
                }
            }
            for key in dict.keys.sorted() {
                if let candidate = dict[key]?.asString, !candidate.isEmpty, candidate.count < 90 {
                    return candidate
                }
            }
            if let compact = try? value?.toJSONString(prettyPrinted: false) {
                return String(compact.prefix(90))
            }
        }
        return String(rawInput.prefix(90))
    }

    public static func buildLineDiff(
        callId: String,
        oldString: String,
        newString: String
    ) -> (lines: [DiffLine], adds: Int, dels: Int) {
        let oldLines = oldString.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = newString.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var prefix = 0
        while prefix < oldLines.count && prefix < newLines.count && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < (oldLines.count - prefix)
            && suffix < (newLines.count - prefix)
            && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix]
        {
            suffix += 1
        }

        struct RawOp {
            let kind: String
            let oldNo: Int?
            let newNo: Int?
            let rawText: String
        }

        var ops: [RawOp] = []
        ops.reserveCapacity(oldLines.count + newLines.count)

        for idx in 0..<prefix {
            ops.append(RawOp(kind: "ctx", oldNo: idx + 1, newNo: idx + 1, rawText: oldLines[idx]))
        }

        let oldMid = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newMid = Array(newLines[prefix..<(newLines.count - suffix)])

        if !oldMid.isEmpty && !newMid.isEmpty && (oldMid.count * newMid.count <= 90_000) {
            let m = oldMid.count
            let n = newMid.count
            var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldMid[i] == newMid[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
            var i = 0
            var j = 0
            while i < m && j < n {
                if oldMid[i] == newMid[j] {
                    ops.append(RawOp(kind: "ctx", oldNo: prefix + i + 1, newNo: prefix + j + 1, rawText: oldMid[i]))
                    i += 1
                    j += 1
                } else if dp[i + 1][j] >= dp[i][j + 1] {
                    ops.append(RawOp(kind: "del", oldNo: prefix + i + 1, newNo: nil, rawText: oldMid[i]))
                    i += 1
                } else {
                    ops.append(RawOp(kind: "add", oldNo: nil, newNo: prefix + j + 1, rawText: newMid[j]))
                    j += 1
                }
            }
            while i < m {
                ops.append(RawOp(kind: "del", oldNo: prefix + i + 1, newNo: nil, rawText: oldMid[i]))
                i += 1
            }
            while j < n {
                ops.append(RawOp(kind: "add", oldNo: nil, newNo: prefix + j + 1, rawText: newMid[j]))
                j += 1
            }
        } else {
            for i in 0..<oldMid.count {
                ops.append(RawOp(kind: "del", oldNo: prefix + i + 1, newNo: nil, rawText: oldMid[i]))
            }
            for j in 0..<newMid.count {
                ops.append(RawOp(kind: "add", oldNo: nil, newNo: prefix + j + 1, rawText: newMid[j]))
            }
        }

        for idx in 0..<suffix {
            let oldIdx = oldLines.count - suffix + idx
            let newIdx = newLines.count - suffix + idx
            ops.append(RawOp(kind: "ctx", oldNo: oldIdx + 1, newNo: newIdx + 1, rawText: oldLines[oldIdx]))
        }

        var adds = 0
        var dels = 0
        var lines: [DiffLine] = []
        lines.reserveCapacity(ops.count)

        for (lineIndex, op) in ops.enumerated() {
            let marker: String
            let lineNoLabel: String
            switch op.kind {
            case "add":
                adds += 1
                marker = "+ "
                lineNoLabel = String(format: "    %3d", op.newNo ?? 0)
            case "del":
                dels += 1
                marker = "- "
                lineNoLabel = String(format: "%3d    ", op.oldNo ?? 0)
            default:
                marker = "  "
                lineNoLabel = String(format: "%3d %3d", op.oldNo ?? 0, op.newNo ?? 0)
            }
            lines.append(
                DiffLine(
                    id: "\(callId):diff:\(lineIndex)",
                    kind: op.kind,
                    oldLineNumber: op.oldNo,
                    newLineNumber: op.newNo,
                    lineNo: lineNoLabel,
                    text: marker + op.rawText
                )
            )
        }

        return (lines: lines, adds: adds, dels: dels)
    }

    private static func stripMarkupTagsForPreview(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(min(text.count, 128))
        var insideTag = false
        for ch in text {
            if ch == "<" {
                insideTag = true
                continue
            }
            if ch == ">" && insideTag {
                insideTag = false
                out.append(" ")
                continue
            }
            if !insideTag {
                out.append(ch == "\n" || ch == "\r" || ch == "\t" ? " " : ch)
            }
        }
        let collapsed = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(collapsed.prefix(80))
    }

    private static func stripLeadingNumberedGutterIfPresent(_ content: String) -> String {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count > 1 else { return content }
        let sample = lines.prefix(5)
        let allHaveTabNumber = sample.allSatisfy { line in
            if line.isEmpty { return true }
            guard let tabIdx = line.firstIndex(of: "\t") else { return false }
            let prefix = line[..<tabIdx].trimmingCharacters(in: .whitespaces)
            return !prefix.isEmpty && prefix.allSatisfy(\.isNumber)
        }
        guard allHaveTabNumber else { return content }
        return lines.map { line in
            guard let tabIdx = line.firstIndex(of: "\t") else { return line }
            let prefix = line[..<tabIdx].trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty && prefix.allSatisfy(\.isNumber) {
                return String(line[line.index(after: tabIdx)...])
            }
            return line
        }.joined(separator: "\n")
    }
}
