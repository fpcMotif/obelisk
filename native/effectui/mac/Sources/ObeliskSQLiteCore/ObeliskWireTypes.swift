// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

/// Encodes `nil` values as explicit JSON `null` keys (rather than omitting keys
/// as Swift's synthesized `Optional` `Codable` does), matching Effect
/// `Schema.NullOr(...)` 1:1 even when encoded with a default `JSONEncoder()`.
@propertyWrapper
public struct NullCodable<T: Codable & Sendable>: Codable, Sendable {
    public var wrappedValue: T?

    public init(wrappedValue: T?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.wrappedValue = nil
        } else {
            self.wrappedValue = try container.decode(T.self)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch wrappedValue {
        case .some(let value):
            try container.encode(value)
        case .none:
            try container.encodeNil()
        }
    }
}

extension NullCodable: Equatable where T: Equatable {}
extension NullCodable: Hashable where T: Hashable {}

extension NullCodable: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) {
        self.wrappedValue = nil
    }
}

extension KeyedDecodingContainer {
    public func decode<T: Codable & Sendable>(
        _ type: NullCodable<T>.Type,
        forKey key: Key
    ) throws -> NullCodable<T> {
        if let present = try decodeIfPresent(type, forKey: key) {
            return present
        }
        return NullCodable(wrappedValue: nil)
    }
}

/// Accepts `{}` or `null` for zero-argument native service requests.
public struct EmptyServiceInput: Codable, Sendable, Equatable {
    private struct EmptyCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        if (try? decoder.container(keyedBy: EmptyCodingKey.self)) != nil {
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            return
        }
        throw DecodingError.typeMismatch(
            EmptyServiceInput.self,
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Expected empty object {} or null"
            )
        )
    }

    public func encode(to encoder: Encoder) throws {
        _ = encoder.container(keyedBy: EmptyCodingKey.self)
    }
}

/// Canonical native service channel names matching `OBELISK_SERVICE_NAMES` in `services.ts` 1:1.
public enum ObeliskServiceNames {
    public static let getBootstrap = "Obelisk.GetBootstrap"
    public static let queryCatalogue = "Obelisk.QueryCatalogue"
    public static let queryFacets = "Obelisk.QueryFacets"
    public static let querySessionRows = "Obelisk.QuerySessionRows"
    public static let querySubagentRows = "Obelisk.QuerySubagentRows"
    public static let queryMemories = "Obelisk.QueryMemories"
    public static let readMemoryBody = "Obelisk.ReadMemoryBody"
    public static let waitDatabaseChange = "Obelisk.WaitDatabaseChange"
    public static let revealPath = "Obelisk.RevealPath"
    public static let openFileRef = "Obelisk.OpenFileRef"
    public static let runBuild = "Obelisk.RunBuild"
    public static let setSpotlightExcluded = "Obelisk.SetSpotlightExcluded"

    public static let all: [String] = [
        getBootstrap,
        queryCatalogue,
        queryFacets,
        querySessionRows,
        querySubagentRows,
        queryMemories,
        readMemoryBody,
        waitDatabaseChange,
        revealPath,
        openFileRef,
        runBuild,
        setSpotlightExcluded,
    ]
}

public enum StorageLayout: String, Codable, Sendable, Equatable {
    case custom
    case legacy
    case xdg
}

public enum EditorScheme: String, Codable, Sendable, Equatable, CaseIterable {
    case vscode = "vscode"
    case vscodeInsiders = "vscode-insiders"
    case cursor = "cursor"
    case windsurf = "windsurf"
    case zed = "zed"
}

public struct SqlitePragmas: Codable, Sendable, Equatable {
    public var journal_mode: String
    public var busy_timeout: Int
    public var cache_size: Int
    public var mmap_size: Int64
    public var query_only: Int

    public init(
        journal_mode: String,
        busy_timeout: Int,
        cache_size: Int,
        mmap_size: Int64,
        query_only: Int
    ) {
        self.journal_mode = journal_mode
        self.busy_timeout = busy_timeout
        self.cache_size = cache_size
        self.mmap_size = mmap_size
        self.query_only = query_only
    }
}

public struct SettingsBootstrap: Codable, Sendable, Equatable {
    public var layout: StorageLayout
    public var data_dir: String
    public var config_dir: String
    public var db_path: String
    public var db_exists: Bool
    public var db_size_bytes: Int64
    public var wal_size_bytes: Int64
    public var settings_path: String
    public var writer_lock_path: String
    public var spotlight_excluded: Bool
    public var editor_scheme: EditorScheme
    public var sqlite_pragmas: SqlitePragmas
    @NullCodable public var settings_error: String?

    public init(
        layout: StorageLayout,
        data_dir: String,
        config_dir: String,
        db_path: String,
        db_exists: Bool,
        db_size_bytes: Int64,
        wal_size_bytes: Int64,
        settings_path: String,
        writer_lock_path: String,
        spotlight_excluded: Bool,
        editor_scheme: EditorScheme,
        sqlite_pragmas: SqlitePragmas,
        settings_error: String? = nil
    ) {
        self.layout = layout
        self.data_dir = data_dir
        self.config_dir = config_dir
        self.db_path = db_path
        self.db_exists = db_exists
        self.db_size_bytes = db_size_bytes
        self.wal_size_bytes = wal_size_bytes
        self.settings_path = settings_path
        self.writer_lock_path = writer_lock_path
        self.spotlight_excluded = spotlight_excluded
        self.editor_scheme = editor_scheme
        self.sqlite_pragmas = sqlite_pragmas
        self.settings_error = settings_error
    }
}

public struct SessionSummary: Codable, Sendable, Equatable {
    public var id: String
    @NullCodable public var title: String?
    @NullCodable public var project: String?
    @NullCodable public var project_path: String?
    @NullCodable public var started_at: String?
    @NullCodable public var ended_at: String?
    @NullCodable public var git_branch: String?
    @NullCodable public var version: String?
    public var message_count: Int
    @NullCodable public var jsonl_path: String?
    public var source: String
    @NullCodable public var fts_snippet: String?

    public init(
        id: String,
        title: String? = nil,
        project: String? = nil,
        project_path: String? = nil,
        started_at: String? = nil,
        ended_at: String? = nil,
        git_branch: String? = nil,
        version: String? = nil,
        message_count: Int = 0,
        jsonl_path: String? = nil,
        source: String = "claude",
        fts_snippet: String? = nil
    ) {
        self.id = id
        self.title = title
        self.project = project
        self.project_path = project_path
        self.started_at = started_at
        self.ended_at = ended_at
        self.git_branch = git_branch
        self.version = version
        self.message_count = message_count
        self.jsonl_path = jsonl_path
        self.source = source
        self.fts_snippet = fts_snippet
    }
}

public struct ProjectFacet: Codable, Sendable, Equatable {
    public var project: String
    @NullCodable public var project_path: String?
    public var session_count: Int
    @NullCodable public var last_active: String?

    public init(
        project: String,
        project_path: String? = nil,
        session_count: Int,
        last_active: String? = nil
    ) {
        self.project = project
        self.project_path = project_path
        self.session_count = session_count
        self.last_active = last_active
    }
}

public struct FacetsInput: Codable, Sendable, Equatable {
    public var source: String

    public init(source: String = "all") {
        self.source = source
    }
}

public struct FacetsResult: Codable, Sendable, Equatable {
    public var sources: [String]
    public var projects: [ProjectFacet]
    public var total_sessions: Int
    public var quiet_sessions: Int
    public var active_memories: Int
    public var archived_memories: Int

    public init(
        sources: [String],
        projects: [ProjectFacet],
        total_sessions: Int,
        quiet_sessions: Int,
        active_memories: Int,
        archived_memories: Int
    ) {
        self.sources = sources
        self.projects = projects
        self.total_sessions = total_sessions
        self.quiet_sessions = quiet_sessions
        self.active_memories = active_memories
        self.archived_memories = archived_memories
    }
}

public struct CatalogueInput: Codable, Sendable, Equatable {
    public var query: String
    public var source: String
    public var project: String
    public var quiet: Bool
    public var limit: Int
    public var offset: Int

    public init(
        query: String = "",
        source: String = "all",
        project: String = "all",
        quiet: Bool = false,
        limit: Int = 60,
        offset: Int = 0
    ) {
        self.query = query
        self.source = source
        self.project = project
        self.quiet = quiet
        self.limit = limit
        self.offset = offset
    }
}

public struct CatalogueResult: Codable, Sendable, Equatable {
    public var sessions: [SessionSummary]
    public var total_count: Int
    public var quiet_count: Int
    public var has_more: Bool

    public init(
        sessions: [SessionSummary],
        total_count: Int,
        quiet_count: Int,
        has_more: Bool
    ) {
        self.sessions = sessions
        self.total_count = total_count
        self.quiet_count = quiet_count
        self.has_more = has_more
    }
}

public struct MessageRow: Codable, Sendable, Equatable {
    public var uuid: String
    @NullCodable public var session_id: String?
    @NullCodable public var type: String?
    @NullCodable public var parent_uuid: String?
    @NullCodable public var timestamp: String?
    @NullCodable public var role: String?
    @NullCodable public var text: String?
    @NullCodable public var content_type: String?
    @NullCodable public var is_meta: Int?
    @NullCodable public var visibility: String?
    @NullCodable public var model: String?
    @NullCodable public var is_sidechain: Int?
    @NullCodable public var agent_id: String?
    @NullCodable public var input_tokens: Int?
    @NullCodable public var output_tokens: Int?
    @NullCodable public var cwd: String?
    @NullCodable public var skill: String?
    @NullCodable public var turn_duration_ms: Int?
    @NullCodable public var source: String?
    @NullCodable public var harness_kind: String?

    public init(
        uuid: String,
        session_id: String? = nil,
        type: String? = nil,
        parent_uuid: String? = nil,
        timestamp: String? = nil,
        role: String? = nil,
        text: String? = nil,
        content_type: String? = nil,
        is_meta: Int? = nil,
        visibility: String? = nil,
        model: String? = nil,
        is_sidechain: Int? = nil,
        agent_id: String? = nil,
        input_tokens: Int? = nil,
        output_tokens: Int? = nil,
        cwd: String? = nil,
        skill: String? = nil,
        turn_duration_ms: Int? = nil,
        source: String? = nil,
        harness_kind: String? = nil
    ) {
        self.uuid = uuid
        self.session_id = session_id
        self.type = type
        self.parent_uuid = parent_uuid
        self.timestamp = timestamp
        self.role = role
        self.text = text
        self.content_type = content_type
        self.is_meta = is_meta
        self.visibility = visibility
        self.model = model
        self.is_sidechain = is_sidechain
        self.agent_id = agent_id
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
        self.cwd = cwd
        self.skill = skill
        self.turn_duration_ms = turn_duration_ms
        self.source = source
        self.harness_kind = harness_kind
    }
}

public struct ToolCallRow: Codable, Sendable, Equatable {
    public var id: String
    @NullCodable public var message_uuid: String?
    @NullCodable public var session_id: String?
    @NullCodable public var name: String?
    @NullCodable public var presentation: String?
    @NullCodable public var input_json: String?
    @NullCodable public var file_path: String?

    public init(
        id: String,
        message_uuid: String? = nil,
        session_id: String? = nil,
        name: String? = nil,
        presentation: String? = nil,
        input_json: String? = nil,
        file_path: String? = nil
    ) {
        self.id = id
        self.message_uuid = message_uuid
        self.session_id = session_id
        self.name = name
        self.presentation = presentation
        self.input_json = input_json
        self.file_path = file_path
    }
}

public struct ToolResultRow: Codable, Sendable, Equatable {
    public var tool_use_id: String
    @NullCodable public var message_uuid: String?
    @NullCodable public var session_id: String?
    @NullCodable public var content: String?
    @NullCodable public var file_path: String?
    @NullCodable public var is_error: Int?

    public init(
        tool_use_id: String,
        message_uuid: String? = nil,
        session_id: String? = nil,
        content: String? = nil,
        file_path: String? = nil,
        is_error: Int? = nil
    ) {
        self.tool_use_id = tool_use_id
        self.message_uuid = message_uuid
        self.session_id = session_id
        self.content = content
        self.file_path = file_path
        self.is_error = is_error
    }
}

public struct SubagentRow: Codable, Sendable, Equatable {
    public var agent_id: String
    @NullCodable public var session_id: String?
    @NullCodable public var parent_tool_use_id: String?
    @NullCodable public var agent_type: String?
    @NullCodable public var description: String?
    @NullCodable public var duration_ms: Int?
    @NullCodable public var total_tokens: Int?

    public init(
        agent_id: String,
        session_id: String? = nil,
        parent_tool_use_id: String? = nil,
        agent_type: String? = nil,
        description: String? = nil,
        duration_ms: Int? = nil,
        total_tokens: Int? = nil
    ) {
        self.agent_id = agent_id
        self.session_id = session_id
        self.parent_tool_use_id = parent_tool_use_id
        self.agent_type = agent_type
        self.description = description
        self.duration_ms = duration_ms
        self.total_tokens = total_tokens
    }
}

public struct WorkflowRow: Codable, Sendable, Equatable {
    public var run_id: String
    @NullCodable public var session_id: String?
    @NullCodable public var parent_tool_use_id: String?
    @NullCodable public var task_id: String?
    @NullCodable public var script: String?
    @NullCodable public var result_json: String?
    @NullCodable public var timestamp: String?
    @NullCodable public var agent_count: Int?
    @NullCodable public var duration_ms: Int?
    @NullCodable public var total_tokens: Int?
    @NullCodable public var status: String?
    @NullCodable public var workflow_name: String?

    public init(
        run_id: String,
        session_id: String? = nil,
        parent_tool_use_id: String? = nil,
        task_id: String? = nil,
        script: String? = nil,
        result_json: String? = nil,
        timestamp: String? = nil,
        agent_count: Int? = nil,
        duration_ms: Int? = nil,
        total_tokens: Int? = nil,
        status: String? = nil,
        workflow_name: String? = nil
    ) {
        self.run_id = run_id
        self.session_id = session_id
        self.parent_tool_use_id = parent_tool_use_id
        self.task_id = task_id
        self.script = script
        self.result_json = result_json
        self.timestamp = timestamp
        self.agent_count = agent_count
        self.duration_ms = duration_ms
        self.total_tokens = total_tokens
        self.status = status
        self.workflow_name = workflow_name
    }
}

public struct WorkflowAgentRow: Codable, Sendable, Equatable {
    public var agent_id: String
    @NullCodable public var run_id: String?
    @NullCodable public var session_id: String?
    @NullCodable public var agent_type: String?
    @NullCodable public var description: String?
    @NullCodable public var phase: String?
    @NullCodable public var label: String?
    @NullCodable public var model: String?
    @NullCodable public var state: String?
    @NullCodable public var duration_ms: Int?
    @NullCodable public var tokens: Int?
    @NullCodable public var tool_calls: Int?

    public init(
        agent_id: String,
        run_id: String? = nil,
        session_id: String? = nil,
        agent_type: String? = nil,
        description: String? = nil,
        phase: String? = nil,
        label: String? = nil,
        model: String? = nil,
        state: String? = nil,
        duration_ms: Int? = nil,
        tokens: Int? = nil,
        tool_calls: Int? = nil
    ) {
        self.agent_id = agent_id
        self.run_id = run_id
        self.session_id = session_id
        self.agent_type = agent_type
        self.description = description
        self.phase = phase
        self.label = label
        self.model = model
        self.state = state
        self.duration_ms = duration_ms
        self.tokens = tokens
        self.tool_calls = tool_calls
    }
}

public struct SummaryRow: Codable, Sendable, Equatable {
    public var id: String
    @NullCodable public var session_id: String?
    @NullCodable public var timestamp: String?
    @NullCodable public var source: String?
    @NullCodable public var content: String?
    @NullCodable public var visibility: String?
    @NullCodable public var input_tokens: Int?
    @NullCodable public var output_tokens: Int?

    public init(
        id: String,
        session_id: String? = nil,
        timestamp: String? = nil,
        source: String? = nil,
        content: String? = nil,
        visibility: String? = nil,
        input_tokens: Int? = nil,
        output_tokens: Int? = nil
    ) {
        self.id = id
        self.session_id = session_id
        self.timestamp = timestamp
        self.source = source
        self.content = content
        self.visibility = visibility
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
    }
}

public struct SessionRowsInput: Codable, Sendable, Equatable {
    public var sessionId: String
    @NullCodable public var limit: Int?

    public init(sessionId: String, limit: Int? = nil) {
        self.sessionId = sessionId
        self.limit = limit
    }
}

public struct SessionRowsResult: Codable, Sendable, Equatable {
    @NullCodable public var session: SessionSummary?
    public var messages: [MessageRow]
    public var tool_calls: [ToolCallRow]
    public var tool_results: [ToolResultRow]
    public var subagents: [SubagentRow]
    public var workflows: [WorkflowRow]
    public var workflow_agents: [WorkflowAgentRow]
    public var summaries: [SummaryRow]
    public var total_visible_messages: Int
    public var truncated: Bool

    public init(
        session: SessionSummary? = nil,
        messages: [MessageRow] = [],
        tool_calls: [ToolCallRow] = [],
        tool_results: [ToolResultRow] = [],
        subagents: [SubagentRow] = [],
        workflows: [WorkflowRow] = [],
        workflow_agents: [WorkflowAgentRow] = [],
        summaries: [SummaryRow] = [],
        total_visible_messages: Int = 0,
        truncated: Bool = false
    ) {
        self.session = session
        self.messages = messages
        self.tool_calls = tool_calls
        self.tool_results = tool_results
        self.subagents = subagents
        self.workflows = workflows
        self.workflow_agents = workflow_agents
        self.summaries = summaries
        self.total_visible_messages = total_visible_messages
        self.truncated = truncated
    }
}

public struct SubagentRowsInput: Codable, Sendable, Equatable {
    public var agentId: String

    public init(agentId: String) {
        self.agentId = agentId
    }
}

public struct SubagentRowsResult: Codable, Sendable, Equatable {
    public var agent_id: String
    public var messages: [MessageRow]
    public var tool_calls: [ToolCallRow]
    public var tool_results: [ToolResultRow]

    public init(
        agent_id: String,
        messages: [MessageRow] = [],
        tool_calls: [ToolCallRow] = [],
        tool_results: [ToolResultRow] = []
    ) {
        self.agent_id = agent_id
        self.messages = messages
        self.tool_calls = tool_calls
        self.tool_results = tool_results
    }
}

public struct MemoryRecord: Codable, Sendable, Equatable {
    public var id: String
    @NullCodable public var body: String?
    @NullCodable public var updated_at: String?
    @NullCodable public var deleted_at: String?
    @NullCodable public var deleted_reason: String?
    @NullCodable public var session_id: String?
    @NullCodable public var session_title: String?
    @NullCodable public var project: String?
    @NullCodable public var message_start: String?
    @NullCodable public var message_end: String?
    @NullCodable public var path: String?
    @NullCodable public var anchors: String?
    @NullCodable public var summary: String?
    @NullCodable public var created_at: String?

    public init(
        id: String,
        body: String? = nil,
        updated_at: String? = nil,
        deleted_at: String? = nil,
        deleted_reason: String? = nil,
        session_id: String? = nil,
        session_title: String? = nil,
        project: String? = nil,
        message_start: String? = nil,
        message_end: String? = nil,
        path: String? = nil,
        anchors: String? = nil,
        summary: String? = nil,
        created_at: String? = nil
    ) {
        self.id = id
        self.body = body
        self.updated_at = updated_at
        self.deleted_at = deleted_at
        self.deleted_reason = deleted_reason
        self.session_id = session_id
        self.session_title = session_title
        self.project = project
        self.message_start = message_start
        self.message_end = message_end
        self.path = path
        self.anchors = anchors
        self.summary = summary
        self.created_at = created_at
    }
}

public struct MemoriesInput: Codable, Sendable, Equatable {
    public var query: String
    public var includeArchived: Bool
    public var limit: Int

    public init(
        query: String = "",
        includeArchived: Bool = false,
        limit: Int = 100
    ) {
        self.query = query
        self.includeArchived = includeArchived
        self.limit = limit
    }
}

public struct MemoriesResult: Codable, Sendable, Equatable {
    public var memories: [MemoryRecord]
    public var active_count: Int
    public var archived_count: Int

    public init(
        memories: [MemoryRecord],
        active_count: Int,
        archived_count: Int
    ) {
        self.memories = memories
        self.active_count = active_count
        self.archived_count = archived_count
    }
}

public struct MemoryBodyInput: Codable, Sendable, Equatable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}

public enum MemoryBodySource: String, Codable, Sendable, Equatable {
    case inline
    case file
    case missing
}

public struct MemoryBodyResult: Codable, Sendable, Equatable {
    public var id: String
    @NullCodable public var body: String?
    public var resolved_from: MemoryBodySource

    public init(
        id: String,
        body: String? = nil,
        resolved_from: MemoryBodySource
    ) {
        self.id = id
        self.body = body
        self.resolved_from = resolved_from
    }
}

public struct RevealPathInput: Codable, Sendable, Equatable {
    public var path: String
    @NullCodable public var sessionId: String?

    public init(path: String, sessionId: String? = nil) {
        self.path = path
        self.sessionId = sessionId
    }
}

public struct OpenFileRefInput: Codable, Sendable, Equatable {
    public var path: String
    @NullCodable public var sessionId: String?
    @NullCodable public var memoryId: String?
    @NullCodable public var line: Int?
    @NullCodable public var column: Int?

    public init(
        path: String,
        sessionId: String? = nil,
        memoryId: String? = nil,
        line: Int? = nil,
        column: Int? = nil
    ) {
        self.path = path
        self.sessionId = sessionId
        self.memoryId = memoryId
        self.line = line
        self.column = column
    }
}

public struct ActionResult: Codable, Sendable, Equatable {
    public var ok: Bool
    @NullCodable public var message: String?
    @NullCodable public var error: String?

    public init(
        ok: Bool,
        message: String? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.message = message
        self.error = error
    }
}

public struct BuildResult: Codable, Sendable, Equatable {
    public var ok: Bool
    @NullCodable public var db: String?
    @NullCodable public var error: String?
    public var duration_ms: Int

    public init(
        ok: Bool,
        db: String? = nil,
        error: String? = nil,
        duration_ms: Int
    ) {
        self.ok = ok
        self.db = db
        self.error = error
        self.duration_ms = duration_ms
    }
}

public struct SpotlightInput: Codable, Sendable, Equatable {
    public var excluded: Bool

    public init(excluded: Bool) {
        self.excluded = excluded
    }
}

public struct SpotlightResult: Codable, Sendable, Equatable {
    public var excluded: Bool
    public var marker_path: String
    @NullCodable public var error: String?

    public init(
        excluded: Bool,
        marker_path: String,
        error: String? = nil
    ) {
        self.excluded = excluded
        self.marker_path = marker_path
        self.error = error
    }
}

public struct WaitDatabaseChangeInput: Codable, Sendable, Equatable {
    public var sinceRevision: Int

    public init(sinceRevision: Int) {
        self.sinceRevision = sinceRevision
    }
}

public struct DatabaseChangeResult: Codable, Sendable, Equatable {
    public var revision: Int

    public init(revision: Int) {
        self.revision = revision
    }
}
