// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

public enum ObeliskFormatting {
    public static func formatProjectLabel(slug: String?, projectPath: String? = nil) -> String {
        if let projectPath, !projectPath.isEmpty {
            let parts = projectPath.split(separator: "/", omittingEmptySubsequences: true)
            if let last = parts.last, !last.isEmpty {
                return String(last)
            }
        }
        guard let slug, !slug.isEmpty else {
            return "(no project)"
        }
        let stripped = slug.drop(while: { $0 == "-" })
        return stripped.isEmpty ? slug : String(stripped)
    }

    public static func isNoiseProject(label: String, sessionCount: Int) -> Bool {
        guard sessionCount <= 1 else { return false }
        let lower = label.lowercased()
        if lower.hasPrefix("od-conn-test") {
            return true
        }
        var hexRun = 0
        for scalar in lower.unicodeScalars {
            let v = scalar.value
            let isHex = (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x66)
            if isHex {
                hexRun += 1
                if hexRun >= 6 {
                    return true
                }
            } else {
                break
            }
        }
        return false
    }

    public static func formatUpdatedLabel(_ timestamp: String?) -> String {
        guard let timestamp, !timestamp.isEmpty else { return "" }
        if timestamp.count >= 16 {
            let chars = Array(timestamp)
            if chars.count >= 16, chars[4] == "-", chars[7] == "-", (chars[10] == "T" || chars[10] == " ") {
                let datePart = String(chars[0..<10])
                let timePart = String(chars[11..<16])
                return "\(datePart) \(timePart)"
            }
        }
        return timestamp
    }

    public static func formatTimeLabel(_ timestamp: String?) -> String {
        guard let timestamp, !timestamp.isEmpty else { return "" }
        let chars = Array(timestamp)
        if chars.count >= 16, (chars[10] == "T" || chars[10] == " ") {
            return String(chars[11..<16])
        }
        return timestamp
    }

    public static func formatDurationMs(_ durationMs: Int?) -> String {
        guard let durationMs, durationMs > 0 else { return "" }
        if durationMs < 1_000 {
            return "\(durationMs)ms"
        }
        if durationMs < 60_000 {
            let secs = Double(durationMs) / 1_000.0
            return String(format: "%.1fs", secs)
        }
        let mins = durationMs / 60_000
        let secs = (durationMs % 60_000) / 1_000
        return "\(mins)m \(secs)s"
    }

    public static func formatByteCount(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        if bytes < 1_024 {
            return "\(bytes) B"
        }
        if bytes < 1_048_576 {
            return String(format: "%.1f KB", Double(bytes) / 1_024.0)
        }
        if bytes < 1_073_741_824 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
        }
        return String(format: "%.2f GB", Double(bytes) / 1_073_741_824.0)
    }
}

// MARK: - Stats, Projects, Catalogue & Search Models

public struct ObeliskStats: Sendable, Equatable, Codable {
    public let totalSessions: Int
    public let quietSessions: Int
    public let activeMemories: Int
    public let archivedMemories: Int

    public init(
        totalSessions: Int = 0,
        quietSessions: Int = 0,
        activeMemories: Int = 0,
        archivedMemories: Int = 0
    ) {
        self.totalSessions = totalSessions
        self.quietSessions = quietSessions
        self.activeMemories = activeMemories
        self.archivedMemories = archivedMemories
    }
}

public struct ProjectSummary: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let label: String
    public let projectPath: String?
    public let sessionCount: Int
    public let lastActive: String?
    public let isNoise: Bool

    public var project: String { id }

    public init(
        id: String,
        label: String? = nil,
        projectPath: String? = nil,
        sessionCount: Int,
        lastActive: String? = nil,
        isNoise: Bool? = nil
    ) {
        self.id = id
        let computedLabel = label ?? ObeliskFormatting.formatProjectLabel(slug: id, projectPath: projectPath)
        self.label = computedLabel
        self.projectPath = projectPath
        self.sessionCount = sessionCount
        self.lastActive = lastActive
        self.isNoise = isNoise ?? ObeliskFormatting.isNoiseProject(label: computedLabel, sessionCount: sessionCount)
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "label": .string(label),
            "projectPath": .string(projectPath ?? ""),
            "sessionCount": .int(sessionCount),
            "isNoise": .bool(isNoise),
        ])
    }
}

public struct SessionSummary: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let title: String
    public let rawTitle: String
    public let project: String
    public let projectLabel: String
    public let projectPath: String
    public let source: String
    public let sourceBadge: String
    public let sourceColor: String
    public let gitBranch: String
    public let version: String
    public let jsonlPath: String
    public let startedAt: String
    public let endedAt: String
    public let updatedLabel: String
    public let messageCount: Int
    public let startedBy: String
    public let isQuiet: Bool

    public init(
        id: String,
        rawTitle: String?,
        project: String?,
        projectPath: String?,
        startedAt: String?,
        endedAt: String?,
        gitBranch: String?,
        version: String?,
        messageCount: Int,
        jsonlPath: String?,
        source: String?,
        startedBy: String? = nil
    ) {
        let raw = rawTitle ?? ""
        let quiet = raw.isEmpty
        let displayTitle = quiet ? "(untitled)" : raw
        let proj = project ?? ""
        let projPath = projectPath ?? ""
        let projLabel = ObeliskFormatting.formatProjectLabel(
            slug: proj.isEmpty ? nil : proj,
            projectPath: projPath.isEmpty ? nil : projPath
        )
        let sourceInfo = ObeliskPaths.sourceDisplayInfo(for: source)
        let startStr = startedAt ?? ""
        let endStr = endedAt ?? ""
        let effectiveTime = endStr.isEmpty ? startStr : endStr

        self.id = id
        self.title = displayTitle
        self.rawTitle = raw
        self.project = proj
        self.projectLabel = projLabel
        self.projectPath = projPath
        self.source = sourceInfo.id
        self.sourceBadge = sourceInfo.badge
        self.sourceColor = sourceInfo.color
        self.gitBranch = gitBranch ?? ""
        self.version = version ?? ""
        self.jsonlPath = jsonlPath ?? ""
        self.startedAt = startStr
        self.endedAt = endStr
        self.updatedLabel = ObeliskFormatting.formatUpdatedLabel(effectiveTime)
        self.messageCount = messageCount
        self.startedBy = startedBy ?? ""
        self.isQuiet = quiet
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "title": .string(title),
            "rawTitle": .string(rawTitle),
            "project": .string(project),
            "projectLabel": .string(projectLabel),
            "projectPath": .string(projectPath),
            "source": .string(source),
            "sourceBadge": .string(sourceBadge),
            "sourceColor": .string(sourceColor),
            "gitBranch": .string(gitBranch),
            "startedAt": .string(startedAt),
            "endedAt": .string(endedAt),
            "updatedLabel": .string(updatedLabel),
            "messageCount": .int(messageCount),
            "startedBy": .string(startedBy),
            "isQuiet": .bool(isQuiet),
        ])
    }
}

public struct CatalogueResult: Sendable, Equatable, Codable {
    public let totalCount: Int
    public let quietCount: Int
    public let hasMore: Bool
    public let sessions: [SessionSummary]
    public let quietList: [SessionSummary]

    public init(
        totalCount: Int,
        quietCount: Int,
        hasMore: Bool,
        sessions: [SessionSummary],
        quietList: [SessionSummary]
    ) {
        self.totalCount = totalCount
        self.quietCount = quietCount
        self.hasMore = hasMore
        self.sessions = sessions
        self.quietList = quietList
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "totalCount": .int(totalCount),
            "quietCount": .int(quietCount),
            "hasMore": .bool(hasMore),
            "sessions": .list(sessions.map { $0.toBridgeValue() }),
            "quietList": .list(quietList.map { $0.toBridgeValue() }),
        ])
    }
}

public struct SearchHit: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let messageUuid: String
    public let sessionId: String
    public let sessionTitle: String
    public let project: String
    public let projectLabel: String
    public let source: String
    public let sourceColor: String
    public let role: String
    public let snippet: String
    public let text: String
    public let timestamp: String
    public let updatedLabel: String
    public let agentId: String
    public let rank: Double

    public init(
        messageUuid: String,
        sessionId: String,
        sessionTitle: String?,
        project: String?,
        projectPath: String?,
        source: String?,
        role: String?,
        snippet: String?,
        text: String?,
        timestamp: String?,
        agentId: String?,
        rank: Double
    ) {
        let proj = project ?? ""
        let projLabel = ObeliskFormatting.formatProjectLabel(
            slug: proj.isEmpty ? nil : proj,
            projectPath: projectPath
        )
        let sourceInfo = ObeliskPaths.sourceDisplayInfo(for: source)
        let rawTitle = sessionTitle ?? ""
        let cleanTitle = rawTitle.isEmpty ? "(untitled)" : rawTitle
        let fullText = text ?? ""
        let rawSnippet = (snippet?.isEmpty == false ? snippet! : String(fullText.prefix(200)))
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ts = timestamp ?? ""
        let normalizedAgentId: String
        if let agentId, !agentId.isEmpty, agentId != sessionId {
            normalizedAgentId = agentId
        } else {
            normalizedAgentId = ""
        }

        self.id = messageUuid
        self.messageUuid = messageUuid
        self.sessionId = sessionId
        self.sessionTitle = cleanTitle
        self.project = proj
        self.projectLabel = projLabel
        self.source = sourceInfo.id
        self.sourceColor = sourceInfo.color
        self.role = (role?.isEmpty == false) ? role! : "assistant"
        self.snippet = rawSnippet
        self.text = fullText
        self.timestamp = ts
        self.updatedLabel = ObeliskFormatting.formatUpdatedLabel(ts)
        self.agentId = normalizedAgentId
        self.rank = rank
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "messageUuid": .string(messageUuid),
            "sessionId": .string(sessionId),
            "sessionTitle": .string(sessionTitle),
            "project": .string(project),
            "projectLabel": .string(projectLabel),
            "source": .string(source),
            "sourceColor": .string(sourceColor),
            "role": .string(role),
            "snippet": .string(snippet),
            "timestamp": .string(timestamp),
            "updatedLabel": .string(updatedLabel),
            "agentId": .string(agentId),
        ])
    }
}

// MARK: - Canonical Transcript Input & Assembled Session Detail Models

public enum CanonicalVisibility: String, Sendable, Equatable, Codable {
    case visible
    case inactive
    case hidden

    public static func normalize(_ raw: String?) -> CanonicalVisibility {
        guard let raw else { return .visible }
        switch raw {
        case "visible":
            return .visible
        case "inactive":
            return .inactive
        default:
            return .hidden
        }
    }
}

public enum ToolPresentation: String, Sendable, Equatable, Codable {
    case `default` = "default"
    case skill = "skill"

    public static func normalize(_ raw: String?) -> ToolPresentation {
        raw == "skill" ? .skill : .default
    }
}

public struct SessionRowInput: Sendable, Equatable, Codable {
    public var id: String
    public var title: String?
    public var project: String?
    public var projectPath: String?
    public var startedAt: String?
    public var endedAt: String?
    public var gitBranch: String?
    public var version: String?
    public var messageCount: Int
    public var jsonlPath: String
    public var source: String
    public var startedBy: String?

    public init(
        id: String,
        title: String? = nil,
        project: String? = nil,
        projectPath: String? = nil,
        startedAt: String? = nil,
        endedAt: String? = nil,
        gitBranch: String? = nil,
        version: String? = nil,
        messageCount: Int = 0,
        jsonlPath: String = "",
        source: String = "claude",
        startedBy: String? = nil
    ) {
        self.id = id
        self.title = title
        self.project = project
        self.projectPath = projectPath
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.gitBranch = gitBranch
        self.version = version
        self.messageCount = messageCount
        self.jsonlPath = jsonlPath
        self.source = source
        self.startedBy = startedBy
    }
}

public struct MessageRowInput: Sendable, Equatable, Codable {
    public var uuid: String
    public var sessionId: String?
    public var type: String?
    public var parentUuid: String?
    public var timestamp: String?
    public var role: String?
    public var text: String?
    public var model: String?
    public var isSidechain: Int?
    public var agentId: String?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var cwd: String?
    public var skill: String?
    public var turnDurationMs: Int?
    public var contentType: String?
    public var isMeta: Int?
    public var visibility: String?
    public var source: String?

    public init(
        uuid: String,
        sessionId: String? = nil,
        type: String? = nil,
        parentUuid: String? = nil,
        timestamp: String? = nil,
        role: String? = nil,
        text: String? = nil,
        model: String? = nil,
        isSidechain: Int? = nil,
        agentId: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cwd: String? = nil,
        skill: String? = nil,
        turnDurationMs: Int? = nil,
        contentType: String? = nil,
        isMeta: Int? = nil,
        visibility: String? = nil,
        source: String? = nil
    ) {
        self.uuid = uuid
        self.sessionId = sessionId
        self.type = type
        self.parentUuid = parentUuid
        self.timestamp = timestamp
        self.role = role
        self.text = text
        self.model = model
        self.isSidechain = isSidechain
        self.agentId = agentId
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cwd = cwd
        self.skill = skill
        self.turnDurationMs = turnDurationMs
        self.contentType = contentType
        self.isMeta = isMeta
        self.visibility = visibility
        self.source = source
    }
}

public struct ToolCallRowInput: Sendable, Equatable, Codable {
    public var id: String
    public var messageUuid: String
    public var sessionId: String?
    public var name: String
    public var presentation: String?
    public var inputJson: String?
    public var filePath: String?

    public init(
        id: String,
        messageUuid: String,
        sessionId: String? = nil,
        name: String,
        presentation: String? = nil,
        inputJson: String? = nil,
        filePath: String? = nil
    ) {
        self.id = id
        self.messageUuid = messageUuid
        self.sessionId = sessionId
        self.name = name
        self.presentation = presentation
        self.inputJson = inputJson
        self.filePath = filePath
    }
}

public struct ToolResultRowInput: Sendable, Equatable, Codable {
    public var toolUseId: String
    public var messageUuid: String
    public var sessionId: String?
    public var content: String?
    public var filePath: String?
    public var isError: Int?

    public init(
        toolUseId: String,
        messageUuid: String,
        sessionId: String? = nil,
        content: String? = nil,
        filePath: String? = nil,
        isError: Int? = nil
    ) {
        self.toolUseId = toolUseId
        self.messageUuid = messageUuid
        self.sessionId = sessionId
        self.content = content
        self.filePath = filePath
        self.isError = isError
    }
}

public struct SubagentRowInput: Sendable, Equatable, Codable {
    public var agentId: String
    public var sessionId: String?
    public var parentToolUseId: String?
    public var agentType: String?
    public var description: String?
    public var durationMs: Int?
    public var totalTokens: Int?

    public init(
        agentId: String,
        sessionId: String? = nil,
        parentToolUseId: String? = nil,
        agentType: String? = nil,
        description: String? = nil,
        durationMs: Int? = nil,
        totalTokens: Int? = nil
    ) {
        self.agentId = agentId
        self.sessionId = sessionId
        self.parentToolUseId = parentToolUseId
        self.agentType = agentType
        self.description = description
        self.durationMs = durationMs
        self.totalTokens = totalTokens
    }
}

public struct WorkflowAgentRowInput: Sendable, Equatable, Codable {
    public var agentId: String
    public var runId: String?
    public var sessionId: String?
    public var agentType: String?
    public var description: String?
    public var phase: String?
    public var label: String?
    public var model: String?
    public var state: String?
    public var durationMs: Int?
    public var tokens: Int?
    public var toolCalls: Int?

    public init(
        agentId: String,
        runId: String? = nil,
        sessionId: String? = nil,
        agentType: String? = nil,
        description: String? = nil,
        phase: String? = nil,
        label: String? = nil,
        model: String? = nil,
        state: String? = nil,
        durationMs: Int? = nil,
        tokens: Int? = nil,
        toolCalls: Int? = nil
    ) {
        self.agentId = agentId
        self.runId = runId
        self.sessionId = sessionId
        self.agentType = agentType
        self.description = description
        self.phase = phase
        self.label = label
        self.model = model
        self.state = state
        self.durationMs = durationMs
        self.tokens = tokens
        self.toolCalls = toolCalls
    }
}

public struct WorkflowRowInput: Sendable, Equatable, Codable {
    public var runId: String
    public var sessionId: String?
    public var parentToolUseId: String?
    public var taskId: String?
    public var script: String?
    public var resultJson: String?
    public var timestamp: String?
    public var agentCount: Int?
    public var durationMs: Int?
    public var totalTokens: Int?
    public var status: String?
    public var workflowName: String?
    public var agents: [WorkflowAgentRowInput]?

    public init(
        runId: String,
        sessionId: String? = nil,
        parentToolUseId: String? = nil,
        taskId: String? = nil,
        script: String? = nil,
        resultJson: String? = nil,
        timestamp: String? = nil,
        agentCount: Int? = nil,
        durationMs: Int? = nil,
        totalTokens: Int? = nil,
        status: String? = nil,
        workflowName: String? = nil,
        agents: [WorkflowAgentRowInput]? = nil
    ) {
        self.runId = runId
        self.sessionId = sessionId
        self.parentToolUseId = parentToolUseId
        self.taskId = taskId
        self.script = script
        self.resultJson = resultJson
        self.timestamp = timestamp
        self.agentCount = agentCount
        self.durationMs = durationMs
        self.totalTokens = totalTokens
        self.status = status
        self.workflowName = workflowName
        self.agents = agents
    }
}

public struct SummaryRowInput: Sendable, Equatable, Codable {
    public var id: String
    public var sessionId: String?
    public var timestamp: String?
    public var source: String?
    public var content: String?
    public var visibility: String?
    public var inputTokens: Int?
    public var outputTokens: Int?

    public init(
        id: String,
        sessionId: String? = nil,
        timestamp: String? = nil,
        source: String? = nil,
        content: String? = nil,
        visibility: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.timestamp = timestamp
        self.source = source
        self.content = content
        self.visibility = visibility
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public struct SessionDetailInput: Sendable, Equatable, Codable {
    public var session: SessionRowInput?
    public var messages: [MessageRowInput]
    public var toolCalls: [ToolCallRowInput]
    public var toolResults: [ToolResultRowInput]
    public var subagents: [SubagentRowInput]
    public var workflows: [WorkflowRowInput]
    public var workflowAgents: [WorkflowAgentRowInput]
    public var summaries: [SummaryRowInput]
    public var isSubagent: Bool
    public var parentSessionId: String?
    public var agentId: String?
    public var agentDescription: String?
    public var parentSessionMeta: SessionRowInput?

    public init(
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
    ) {
        self.session = session
        self.messages = messages
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.subagents = subagents
        self.workflows = workflows
        self.workflowAgents = workflowAgents
        self.summaries = summaries
        self.isSubagent = isSubagent
        self.parentSessionId = parentSessionId
        self.agentId = agentId
        self.agentDescription = agentDescription
        self.parentSessionMeta = parentSessionMeta
    }
}

public struct DiffLine: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let kind: String // "add" | "del" | "ctx"
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let lineNo: String
    public let text: String

    public init(
        id: String,
        kind: String,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        lineNo: String,
        text: String
    ) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.lineNo = lineNo
        self.text = text
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "kind": .string(kind),
            "lineNo": .string(lineNo),
            "text": .string(text),
        ])
    }
}

public struct AssembledToolResult: Sendable, Equatable, Codable {
    public let toolUseId: String
    public let messageUuid: String
    public let sessionId: String
    public let content: String
    public let filePath: String?
    public let isError: Bool

    public init(
        toolUseId: String,
        messageUuid: String,
        sessionId: String,
        content: String,
        filePath: String?,
        isError: Bool
    ) {
        self.toolUseId = toolUseId
        self.messageUuid = messageUuid
        self.sessionId = sessionId
        self.content = content
        self.filePath = filePath
        self.isError = isError
    }
}

public struct AssembledSubagentRef: Sendable, Equatable, Codable {
    public let agentId: String
    public let agentType: String?
    public let description: String?
    public let durationMs: Int?
    public let totalTokens: Int?

    public init(
        agentId: String,
        agentType: String?,
        description: String?,
        durationMs: Int? = nil,
        totalTokens: Int? = nil
    ) {
        self.agentId = agentId
        self.agentType = agentType
        self.description = description
        self.durationMs = durationMs
        self.totalTokens = totalTokens
    }
}

public struct AssembledWorkflowAgent: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let agentId: String
    public let phase: String?
    public let label: String?
    public let state: String?
    public let tokens: Int?
    public let durationMs: Int?
    public let durationLabel: String

    public init(
        id: String? = nil,
        agentId: String,
        phase: String?,
        label: String?,
        state: String?,
        tokens: Int?,
        durationMs: Int?
    ) {
        self.id = id ?? agentId
        self.agentId = agentId
        self.phase = phase
        self.label = label
        self.state = state
        self.tokens = tokens
        self.durationMs = durationMs
        self.durationLabel = ObeliskFormatting.formatDurationMs(durationMs)
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "agentId": .string(agentId),
            "phase": .string(phase ?? "Other"),
            "label": .string(label ?? agentId),
            "state": .string(state ?? ""),
            "tokens": .int(tokens ?? 0),
            "durationLabel": .string(durationLabel),
        ])
    }
}

public struct AssembledWorkflow: Sendable, Equatable, Codable {
    public let runId: String
    public let parentToolUseId: String?
    public let workflowName: String?
    public let status: String?
    public let durationMs: Int?
    public let totalTokens: Int?
    public let agentCount: Int
    public let agents: [AssembledWorkflowAgent]

    public init(
        runId: String,
        parentToolUseId: String?,
        workflowName: String?,
        status: String?,
        durationMs: Int?,
        totalTokens: Int?,
        agentCount: Int,
        agents: [AssembledWorkflowAgent]
    ) {
        self.runId = runId
        self.parentToolUseId = parentToolUseId
        self.workflowName = workflowName
        self.status = status
        self.durationMs = durationMs
        self.totalTokens = totalTokens
        self.agentCount = agentCount
        self.agents = agents
    }
}

public struct AssembledToolCall: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let displayKind: String
    public let presentation: ToolPresentation
    public let inputJson: String
    public let filePath: String?
    public let argPreview: String
    public let command: String
    public let inputPretty: String
    public let inputRaw: String
    public let result: AssembledToolResult?
    public let resultText: String
    public let resultRaw: String
    public let hasResult: Bool
    public let isError: Bool
    public let diffStats: String
    public let diffText: String
    public let diffLines: [DiffLine]
    public let subagent: AssembledSubagentRef?
    public let workflow: AssembledWorkflow?

    public init(
        id: String,
        name: String,
        displayKind: String,
        presentation: ToolPresentation,
        inputJson: String,
        filePath: String?,
        argPreview: String,
        command: String,
        inputPretty: String,
        inputRaw: String,
        result: AssembledToolResult?,
        resultText: String,
        resultRaw: String,
        hasResult: Bool,
        isError: Bool,
        diffStats: String,
        diffText: String,
        diffLines: [DiffLine],
        subagent: AssembledSubagentRef?,
        workflow: AssembledWorkflow?
    ) {
        self.id = id
        self.name = name
        self.displayKind = displayKind
        self.presentation = presentation
        self.inputJson = inputJson
        self.filePath = filePath
        self.argPreview = argPreview
        self.command = command
        self.inputPretty = inputPretty
        self.inputRaw = inputRaw
        self.result = result
        self.resultText = resultText
        self.resultRaw = resultRaw
        self.hasResult = hasResult
        self.isError = isError
        self.diffStats = diffStats
        self.diffText = diffText
        self.diffLines = diffLines
        self.subagent = subagent
        self.workflow = workflow
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "name": .string(name),
            "displayKind": .string(displayKind),
            "presentation": .string(presentation.rawValue),
            "argPreview": .string(argPreview),
            "filePath": .string(filePath ?? ""),
            "command": .string(command),
            "inputPretty": .string(inputPretty),
            "inputRaw": .string(inputRaw),
            "resultText": .string(resultText),
            "resultRaw": .string(resultRaw),
            "hasResult": .bool(hasResult),
            "isError": .bool(isError),
            "diffStats": .string(diffStats),
            "diffText": .string(diffText),
            "diffLines": .list(diffLines.map { $0.toBridgeValue() }),
            "subagentId": .string(subagent?.agentId ?? ""),
            "subagentType": .string(subagent?.agentType ?? ""),
            "subagentDescription": .string(subagent?.description ?? ""),
            "subagentTokens": .int(subagent?.totalTokens ?? 0),
            "subagentDurationLabel": .string(ObeliskFormatting.formatDurationMs(subagent?.durationMs)),
        ])
    }
}

public struct AssembledMessage: Sendable, Equatable, Codable {
    public var uuid: String
    public var sessionId: String?
    public var type: String
    public var parentUuid: String?
    public var timestamp: String?
    public var text: String?
    public var contentType: String?
    public var isMeta: Int
    public var model: String?
    public var cwd: String?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var turnDurationMs: Int?
    public var toolCalls: [AssembledToolCall]
    public var thinking: String?
    public var skillMd: String?

    public init(
        uuid: String,
        sessionId: String?,
        type: String,
        parentUuid: String? = nil,
        timestamp: String?,
        text: String?,
        contentType: String?,
        isMeta: Int,
        model: String? = nil,
        cwd: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        turnDurationMs: Int? = nil,
        toolCalls: [AssembledToolCall] = [],
        thinking: String? = nil,
        skillMd: String? = nil
    ) {
        self.uuid = uuid
        self.sessionId = sessionId
        self.type = type
        self.parentUuid = parentUuid
        self.timestamp = timestamp
        self.text = text
        self.contentType = contentType
        self.isMeta = isMeta
        self.model = model
        self.cwd = cwd
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.turnDurationMs = turnDurationMs
        self.toolCalls = toolCalls
        self.thinking = thinking
        self.skillMd = skillMd
    }
}

public struct TimelineItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let messageUuid: String
    public let kind: String
    public let role: String
    public let isUser: Bool
    public let isMeta: Bool
    public let timestamp: String
    public let timeLabel: String
    public let model: String
    public let cwd: String
    public let text: String
    public let preview: String
    public let thinking: String
    public let hasThinking: Bool
    public let isTruncated: Bool
    public let inputTokens: Int
    public let outputTokens: Int
    public let durationLabel: String
    public let skillName: String
    public let skillArgs: String
    public let skillMd: String
    public let workflowName: String
    public let workflowStatus: String
    public let workflowDurationLabel: String
    public let workflowAgentCount: Int
    public let workflowAgents: [AssembledWorkflowAgent]
    public let toolCalls: [AssembledToolCall]

    public init(
        id: String,
        messageUuid: String,
        kind: String,
        role: String,
        isUser: Bool,
        isMeta: Bool,
        timestamp: String,
        timeLabel: String,
        model: String,
        cwd: String,
        text: String,
        preview: String,
        thinking: String,
        hasThinking: Bool,
        isTruncated: Bool,
        inputTokens: Int,
        outputTokens: Int,
        durationLabel: String,
        skillName: String,
        skillArgs: String,
        skillMd: String,
        workflowName: String,
        workflowStatus: String,
        workflowDurationLabel: String,
        workflowAgentCount: Int,
        workflowAgents: [AssembledWorkflowAgent],
        toolCalls: [AssembledToolCall]
    ) {
        self.id = id
        self.messageUuid = messageUuid
        self.kind = kind
        self.role = role
        self.isUser = isUser
        self.isMeta = isMeta
        self.timestamp = timestamp
        self.timeLabel = timeLabel
        self.model = model
        self.cwd = cwd
        self.text = text
        self.preview = preview
        self.thinking = thinking
        self.hasThinking = hasThinking
        self.isTruncated = isTruncated
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.durationLabel = durationLabel
        self.skillName = skillName
        self.skillArgs = skillArgs
        self.skillMd = skillMd
        self.workflowName = workflowName
        self.workflowStatus = workflowStatus
        self.workflowDurationLabel = workflowDurationLabel
        self.workflowAgentCount = workflowAgentCount
        self.workflowAgents = workflowAgents
        self.toolCalls = toolCalls
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "kind": .string(kind),
            "role": .string(role),
            "isUser": .bool(isUser),
            "isMeta": .bool(isMeta),
            "timestamp": .string(timestamp),
            "timeLabel": .string(timeLabel),
            "model": .string(model),
            "cwd": .string(cwd),
            "text": .string(text),
            "preview": .string(preview),
            "thinking": .string(thinking),
            "hasThinking": .bool(hasThinking),
            "isTruncated": .bool(isTruncated),
            "inputTokens": .int(inputTokens),
            "outputTokens": .int(outputTokens),
            "durationLabel": .string(durationLabel),
            "skillName": .string(skillName),
            "skillArgs": .string(skillArgs),
            "skillMd": .string(skillMd),
            "workflowName": .string(workflowName),
            "workflowStatus": .string(workflowStatus),
            "workflowDurationLabel": .string(workflowDurationLabel),
            "workflowAgentCount": .int(workflowAgentCount),
            "workflowAgents": .list(workflowAgents.map { $0.toBridgeValue() }),
            "toolCalls": .list(toolCalls.map { $0.toBridgeValue() }),
        ])
    }
}

public struct AssembledSummary: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let timestamp: String?
    public let source: String?
    public let content: String
    public let inputTokens: Int?
    public let outputTokens: Int?

    public init(
        id: String,
        timestamp: String?,
        source: String?,
        content: String,
        inputTokens: Int?,
        outputTokens: Int?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.content = content
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "timestamp": .string(timestamp ?? ""),
            "source": .string(source ?? ""),
            "content": .string(content),
            "inputTokens": .int(inputTokens ?? 0),
            "outputTokens": .int(outputTokens ?? 0),
        ])
    }
}

public struct AssembledSessionDetail: Sendable, Equatable, Codable {
    public let session: SessionRowInput?
    public let id: String
    public let title: String
    public let projectLabel: String
    public let projectPath: String
    public let source: String
    public let sourceBadge: String
    public let sourceColor: String
    public let gitBranch: String
    public let version: String
    public let startedAt: String
    public let endedAt: String
    public let updatedLabel: String
    public let jsonlPath: String
    public let startedBy: String
    public let isSubagent: Bool
    public let parentSessionId: String
    public let agentId: String
    public let agentDescription: String
    public let totalInputTokens: Int
    public let totalOutputTokens: Int
    public let visibleItemCount: Int
    public let messages: [AssembledMessage]
    public let workflows: [AssembledWorkflow]
    public let summaries: [AssembledSummary]
    public let items: [TimelineItem]

    public init(
        session: SessionRowInput?,
        id: String,
        title: String,
        projectLabel: String,
        projectPath: String,
        source: String,
        sourceBadge: String,
        sourceColor: String,
        gitBranch: String,
        version: String,
        startedAt: String,
        endedAt: String,
        updatedLabel: String,
        jsonlPath: String,
        startedBy: String,
        isSubagent: Bool,
        parentSessionId: String,
        agentId: String,
        agentDescription: String,
        totalInputTokens: Int,
        totalOutputTokens: Int,
        visibleItemCount: Int,
        messages: [AssembledMessage],
        workflows: [AssembledWorkflow],
        summaries: [AssembledSummary],
        items: [TimelineItem]
    ) {
        self.session = session
        self.id = id
        self.title = title
        self.projectLabel = projectLabel
        self.projectPath = projectPath
        self.source = source
        self.sourceBadge = sourceBadge
        self.sourceColor = sourceColor
        self.gitBranch = gitBranch
        self.version = version
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.updatedLabel = updatedLabel
        self.jsonlPath = jsonlPath
        self.startedBy = startedBy
        self.isSubagent = isSubagent
        self.parentSessionId = parentSessionId
        self.agentId = agentId
        self.agentDescription = agentDescription
        self.totalInputTokens = totalInputTokens
        self.totalOutputTokens = totalOutputTokens
        self.visibleItemCount = visibleItemCount
        self.messages = messages
        self.workflows = workflows
        self.summaries = summaries
        self.items = items
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "found": .bool(true),
            "id": .string(id),
            "title": .string(title),
            "projectLabel": .string(projectLabel),
            "projectPath": .string(projectPath),
            "source": .string(source),
            "sourceBadge": .string(sourceBadge),
            "sourceColor": .string(sourceColor),
            "gitBranch": .string(gitBranch),
            "version": .string(version),
            "startedAt": .string(startedAt),
            "endedAt": .string(endedAt),
            "updatedLabel": .string(updatedLabel),
            "jsonlPath": .string(jsonlPath),
            "startedBy": .string(startedBy),
            "isSubagent": .bool(isSubagent),
            "parentSessionId": .string(parentSessionId),
            "agentId": .string(agentId),
            "agentDescription": .string(agentDescription),
            "totalInputTokens": .int(totalInputTokens),
            "totalOutputTokens": .int(totalOutputTokens),
            "visibleItemCount": .int(visibleItemCount),
            "summaries": .list(summaries.map { $0.toBridgeValue() }),
            "items": .list(items.map { $0.toBridgeValue() }),
        ])
    }

    public static func notFoundPayload(
        id: String,
        isSubagent: Bool = false,
        parentSessionId: String = "",
        agentId: String = ""
    ) -> BridgeValue {
        .record([
            "found": .bool(false),
            "id": .string(id),
            "title": .string(""),
            "projectLabel": .string(""),
            "projectPath": .string(""),
            "source": .string(""),
            "sourceBadge": .string(""),
            "sourceColor": .string("#64748b"),
            "gitBranch": .string(""),
            "version": .string(""),
            "startedAt": .string(""),
            "endedAt": .string(""),
            "updatedLabel": .string(""),
            "jsonlPath": .string(""),
            "startedBy": .string(""),
            "isSubagent": .bool(isSubagent),
            "parentSessionId": .string(parentSessionId),
            "agentId": .string(agentId),
            "agentDescription": .string(""),
            "totalInputTokens": .int(0),
            "totalOutputTokens": .int(0),
            "visibleItemCount": .int(0),
            "summaries": .list([]),
            "items": .list([]),
        ])
    }
}

// MARK: - Memories & Sync-Ready Models

public struct MemoryAnchor: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let label: String
    public let path: String

    public init(id: String, label: String, path: String) {
        self.id = id
        self.label = label
        self.path = path
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "label": .string(label),
            "path": .string(path),
        ])
    }

    public static func decodeAnchors(from anchorsJson: String?) -> [MemoryAnchor] {
        guard let anchorsJson, !anchorsJson.isEmpty,
              let parsed = BridgeValue.fromJSONString(anchorsJson),
              let list = parsed.asList
        else {
            return []
        }
        var output: [MemoryAnchor] = []
        output.reserveCapacity(list.count)
        for (idx, item) in list.enumerated() {
            if let str = item.asString {
                output.append(MemoryAnchor(id: "anchor-\(idx)", label: str, path: str))
            } else if let obj = item.asRecord {
                let path = obj["path"]?.asString ?? obj["file"]?.asString ?? obj["target"]?.asString ?? ""
                let label = obj["label"]?.asString ?? obj["title"]?.asString ?? obj["symbol"]?.asString
                    ?? (path.isEmpty ? "Anchor \(idx + 1)" : path)
                let id = obj["id"]?.asString ?? "anchor-\(idx)"
                output.append(MemoryAnchor(id: id, label: label, path: path))
            }
        }
        return output
    }
}

public struct MemoryRecord: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let sessionId: String?
    public let sessionTitle: String?
    public let project: String?
    public let messageStart: String?
    public let messageEnd: String?
    public let path: String?
    public let anchorsJson: String?
    public let anchors: [MemoryAnchor]
    public let summary: String?
    public var body: String?
    public var bodySource: String
    public let createdAt: String
    public let updatedAt: String
    public let deletedAt: String?
    public let deletedReason: String?
    public var contentHash: String?
    public let syncVersion: Int64?

    public var isArchived: Bool {
        if let deletedAt, !deletedAt.isEmpty {
            return true
        }
        return false
    }

    public init(
        id: String,
        sessionId: String? = nil,
        sessionTitle: String? = nil,
        project: String? = nil,
        messageStart: String? = nil,
        messageEnd: String? = nil,
        path: String? = nil,
        anchorsJson: String? = nil,
        summary: String? = nil,
        body: String? = nil,
        bodySource: String = "none",
        createdAt: String,
        updatedAt: String? = nil,
        deletedAt: String? = nil,
        deletedReason: String? = nil,
        contentHash: String? = nil,
        syncVersion: Int64? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.sessionTitle = sessionTitle
        self.project = project
        self.messageStart = messageStart
        self.messageEnd = messageEnd
        self.path = path
        self.anchorsJson = anchorsJson
        self.anchors = MemoryAnchor.decodeAnchors(from: anchorsJson)
        self.summary = summary
        self.body = body
        self.bodySource = bodySource
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? deletedAt ?? createdAt
        self.deletedAt = deletedAt
        self.deletedReason = deletedReason
        if let contentHash, !contentHash.isEmpty {
            self.contentHash = contentHash
        } else if let body {
            self.contentHash = SHA256Hasher.hexDigest(of: body)
        } else {
            self.contentHash = nil
        }
        self.syncVersion = syncVersion
    }

    internal func rowFieldsDictionary() -> [String: BridgeValue] {
        let proj = project ?? ""
        let projLabel = ObeliskFormatting.formatProjectLabel(slug: proj.isEmpty ? nil : proj)
        let anchorSummary = anchors.map(\.label).joined(separator: ", ")
        let displaySummary: String
        if let summary, !summary.isEmpty {
            displaySummary = summary
        } else if let path, !path.isEmpty {
            let fileName = path.split(separator: "/").last.map(String.init) ?? path
            displaySummary = fileName
        } else {
            displaySummary = id
        }

        return [
            "id": .string(id),
            "sessionId": .string(sessionId ?? ""),
            "sessionTitle": .string(sessionTitle ?? ""),
            "project": .string(proj),
            "projectLabel": .string(projLabel),
            "messageStart": .string(messageStart ?? ""),
            "messageEnd": .string(messageEnd ?? ""),
            "path": .string(path ?? ""),
            "anchorsCount": .int(anchors.count),
            "anchorsSummary": .string(anchorSummary),
            "summary": .string(displaySummary),
            "body": .string(body ?? ""),
            "bodySource": .string(bodySource),
            "createdAt": .string(createdAt),
            "updatedAt": .string(updatedAt),
            "updatedLabel": .string(ObeliskFormatting.formatUpdatedLabel(updatedAt)),
            "deletedAt": .string(deletedAt ?? ""),
            "deletedReason": .string(deletedReason ?? ""),
            "contentHash": .string(contentHash ?? ""),
            "syncVersion": .int(Int(syncVersion ?? 0)),
            "isArchived": .bool(isArchived),
        ]
    }

    public func toRowBridgeValue() -> BridgeValue {
        .record(rowFieldsDictionary())
    }

    public func toDetailBridgeValue() -> BridgeValue {
        var dict = rowFieldsDictionary()
        dict["found"] = .bool(true)
        dict["anchors"] = .list(anchors.map { $0.toBridgeValue() })
        return .record(dict)
    }

    public static func notFoundDetailBridgeValue(id: String) -> BridgeValue {
        .record([
            "found": .bool(false),
            "id": .string(id),
            "sessionId": .string(""),
            "sessionTitle": .string(""),
            "project": .string(""),
            "projectLabel": .string(""),
            "messageStart": .string(""),
            "messageEnd": .string(""),
            "path": .string(""),
            "anchorsCount": .int(0),
            "anchorsSummary": .string(""),
            "summary": .string(""),
            "body": .string(""),
            "bodySource": .string("missing"),
            "createdAt": .string(""),
            "updatedAt": .string(""),
            "updatedLabel": .string(""),
            "deletedAt": .string(""),
            "deletedReason": .string(""),
            "contentHash": .string(""),
            "syncVersion": .int(0),
            "isArchived": .bool(false),
            "anchors": .list([]),
        ])
    }
}

public struct MemoriesResult: Sendable, Equatable, Codable {
    public let activeCount: Int
    public let archivedCount: Int
    public let memories: [MemoryRecord]

    public init(activeCount: Int, archivedCount: Int, memories: [MemoryRecord]) {
        self.activeCount = activeCount
        self.archivedCount = archivedCount
        self.memories = memories
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "activeCount": .int(activeCount),
            "archivedCount": .int(archivedCount),
            "memories": .list(memories.map { $0.toRowBridgeValue() }),
        ])
    }
}

// MARK: - Settings & File Reference Models

public struct ProviderStatusSummary: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let vendor: String
    public let color: String
    public let rootPath: String
    public let status: String
    public let statusText: String
    public let sessionCount: Int
    public let lastIndexed: String

    public init(
        id: String,
        name: String,
        vendor: String,
        color: String,
        rootPath: String,
        status: String,
        statusText: String,
        sessionCount: Int,
        lastIndexed: String
    ) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.color = color
        self.rootPath = rootPath
        self.status = status
        self.statusText = statusText
        self.sessionCount = sessionCount
        self.lastIndexed = lastIndexed
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "id": .string(id),
            "name": .string(name),
            "vendor": .string(vendor),
            "color": .string(color),
            "rootPath": .string(rootPath),
            "status": .string(status),
            "statusText": .string(statusText),
            "sessionCount": .int(sessionCount),
            "lastIndexed": .string(lastIndexed),
        ])
    }
}

public struct SettingsSnapshot: Sendable, Equatable, Codable {
    public let layout: String
    public let dbPath: String
    public let dbExists: Bool
    public let dbSizeBytes: UInt64?
    public let walSizeBytes: UInt64?
    public let dbSizeLabel: String
    public let walSizeLabel: String
    public let configDir: String
    public let dataDir: String
    public let settingsPath: String
    public let writerLockPath: String
    public let recapDir: String
    public let editorScheme: String
    public let autoRefresh: Bool
    public let spotlightExcluded: Bool
    public let spotlightMarkerPath: String
    public let obeliskBinPath: String
    public let cacheLimitLabel: String
    public let mmapLimitLabel: String
    public let busyTimeoutLabel: String
    public let totalSessions: Int
    public let activeMemories: Int
    public let settingsError: String?
    public let providers: [ProviderStatusSummary]

    public init(
        layout: String,
        dbPath: String,
        dbExists: Bool,
        dbSizeBytes: UInt64?,
        walSizeBytes: UInt64?,
        dbSizeLabel: String,
        walSizeLabel: String,
        configDir: String,
        dataDir: String,
        settingsPath: String,
        writerLockPath: String,
        recapDir: String,
        editorScheme: String,
        autoRefresh: Bool,
        spotlightExcluded: Bool,
        spotlightMarkerPath: String,
        obeliskBinPath: String,
        cacheLimitLabel: String = "16 MiB (cache_size = -16384)",
        mmapLimitLabel: String = "64 MiB (mmap_size = 67108864)",
        busyTimeoutLabel: String = "250 ms",
        totalSessions: Int,
        activeMemories: Int,
        settingsError: String? = nil,
        providers: [ProviderStatusSummary]
    ) {
        self.layout = layout
        self.dbPath = dbPath
        self.dbExists = dbExists
        self.dbSizeBytes = dbSizeBytes
        self.walSizeBytes = walSizeBytes
        self.dbSizeLabel = dbSizeLabel
        self.walSizeLabel = walSizeLabel
        self.configDir = configDir
        self.dataDir = dataDir
        self.settingsPath = settingsPath
        self.writerLockPath = writerLockPath
        self.recapDir = recapDir
        self.editorScheme = editorScheme
        self.autoRefresh = autoRefresh
        self.spotlightExcluded = spotlightExcluded
        self.spotlightMarkerPath = spotlightMarkerPath
        self.obeliskBinPath = obeliskBinPath
        self.cacheLimitLabel = cacheLimitLabel
        self.mmapLimitLabel = mmapLimitLabel
        self.busyTimeoutLabel = busyTimeoutLabel
        self.totalSessions = totalSessions
        self.activeMemories = activeMemories
        self.settingsError = settingsError
        self.providers = providers
    }

    public func toBridgeValue() -> BridgeValue {
        .record([
            "layout": .string(layout),
            "dbPath": .string(dbPath),
            "dbExists": .bool(dbExists),
            "dbSizeLabel": .string(dbSizeLabel),
            "walSizeLabel": .string(walSizeLabel),
            "configDir": .string(configDir),
            "dataDir": .string(dataDir),
            "settingsPath": .string(settingsPath),
            "writerLockPath": .string(writerLockPath),
            "recapDir": .string(recapDir),
            "editorScheme": .string(editorScheme),
            "autoRefresh": .bool(autoRefresh),
            "spotlightExcluded": .bool(spotlightExcluded),
            "spotlightMarkerPath": .string(spotlightMarkerPath),
            "obeliskBinPath": .string(obeliskBinPath),
            "cacheLimitLabel": .string(cacheLimitLabel),
            "mmapLimitLabel": .string(mmapLimitLabel),
            "busyTimeoutLabel": .string(busyTimeoutLabel),
            "totalSessions": .int(totalSessions),
            "activeMemories": .int(activeMemories),
            "providers": .list(providers.map { $0.toBridgeValue() }),
        ])
    }
}

public struct ResolvedFileReference: Sendable, Equatable, Codable {
    public let filePath: String
    public let line: Int?
    public let column: Int?
    public let editorScheme: String
    public let editorURLString: String

    public init(
        filePath: String,
        line: Int? = nil,
        column: Int? = nil,
        editorScheme: String = PersistedProviderSettings.defaultEditorScheme
    ) {
        let validScheme = PersistedProviderSettings.supportedEditorSchemes.contains(editorScheme)
            ? editorScheme
            : PersistedProviderSettings.defaultEditorScheme
        self.filePath = filePath
        self.line = (line != nil && line! > 0) ? line : nil
        self.column = (self.line != nil && column != nil && column! > 0) ? column : nil
        self.editorScheme = validScheme
        self.editorURLString = Self.buildEditorURL(
            scheme: validScheme,
            filePath: filePath,
            line: self.line,
            column: self.column
        )
    }

    public static func buildEditorURL(
        scheme: String,
        filePath: String,
        line: Int? = nil,
        column: Int? = nil
    ) -> String {
        let validScheme = PersistedProviderSettings.supportedEditorSchemes.contains(scheme)
            ? scheme
            : PersistedProviderSettings.defaultEditorScheme
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#:")
        let encodedPath = filePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { part in
                String(part).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(part)
            }
            .joined(separator: "/")
        var target = "\(validScheme)://file\(encodedPath.hasPrefix("/") ? encodedPath : "/" + encodedPath)"
        if let line, line > 0 {
            target += ":\(line)"
            if let column, column > 0 {
                target += ":\(column)"
            }
        }
        return target
    }
}
