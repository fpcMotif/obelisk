// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite3
#endif

public enum ObeliskSQLiteError: Error, LocalizedError, Sendable, Equatable {
    case openFailed(String)
    case prepareFailed(sql: String, message: String)
    case stepFailed(sql: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message):
            return message
        case .prepareFailed(let sql, let message):
            return "SQLite prepare failed (\(message)): \(sql)"
        case .stepFailed(let sql, let message):
            return "SQLite execution failed (\(message)): \(sql)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 4-argument deterministic SQLite UDF `(col0, col1, col2, needle) -> 0 | 1`
/// performing full Swift Unicode case-insensitive literal substring matching.
/// Used for both `catalogue_contains(title, project, git_branch, needle)` and
/// `memory_contains(path, summary, body, needle)`.
private let unicodeContains4UDF: @convention(c) (
    OpaquePointer?,
    Int32,
    UnsafeMutablePointer<OpaquePointer?>?
) -> Void = { context, argc, argv in
    guard argc == 4, let argv else {
        sqlite3_result_int(context, 0)
        return
    }
    guard sqlite3_value_type(argv[3]) != SQLITE_NULL,
          let needlePtr = sqlite3_value_text(argv[3])
    else {
        sqlite3_result_int(context, 1)
        return
    }
    let trimmedNeedle = String(cString: needlePtr)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedNeedle.isEmpty {
        sqlite3_result_int(context, 1)
        return
    }
    let needleLower = trimmedNeedle.lowercased()
    for idx in 0..<3 {
        if sqlite3_value_type(argv[idx]) != SQLITE_NULL,
           let valuePtr = sqlite3_value_text(argv[idx]) {
            let haystack = String(cString: valuePtr).lowercased()
            if haystack.contains(needleLower) {
                sqlite3_result_int(context, 1)
                return
            }
        }
    }
    sqlite3_result_int(context, 0)
}

private struct SchemaCapabilities: Sendable {
    let tables: Set<String>
    let columnsByTable: [String: Set<String>]

    func hasTable(_ name: String) -> Bool {
        tables.contains(name)
    }

    func hasColumn(_ table: String, _ column: String) -> Bool {
        columnsByTable[table]?.contains(column) == true
    }

    func expr(
        table: String,
        alias: String,
        column: String,
        fallback: String = "NULL"
    ) -> String {
        if hasColumn(table, column) {
            return "\(alias).\(column)"
        }
        return "\(fallback) AS \(column)"
    }
}

private final class SQLiteConnectionBox {
    let db: OpaquePointer
    let dev: UInt64
    let ino: UInt64
    let schema: SchemaCapabilities
    var statements: [String: OpaquePointer] = [:]
    private var isClosed: Bool = false

    init(db: OpaquePointer, dev: UInt64, ino: UInt64, schema: SchemaCapabilities) {
        self.db = db
        self.dev = dev
        self.ino = ino
        self.schema = schema
    }

    func clearStatements() {
        for stmt in statements.values {
            sqlite3_finalize(stmt)
        }
        statements.removeAll()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        clearStatements()
        sqlite3_close_v2(db)
    }

    deinit {
        close()
    }
}

/// Read-only `libsqlite3` actor owning Obelisk database queries, persistent
/// prepared statements, schema capability introspection, and path security validation.
///
/// Never creates an empty database file if `dbPath` is missing, never writes
/// `__app_heartbeat__`, and never acquires `writer.lock.sqlite`.
public actor ObeliskSQLiteActor {
    private static let defaultBusyTimeoutMs = 250
    private static let defaultCacheSizeKiB = -4096
    private static let defaultMmapSizeBytes: Int64 = 67_108_864
    private static let maxCachedStatements = 64

    private let paths: ObeliskResolvedPaths
    private var connection: SQLiteConnectionBox?

    public init(paths: ObeliskResolvedPaths) {
        self.paths = paths
    }

    public init(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil
    ) throws {
        self.paths = try ObeliskPaths.resolve(env: env, homeDir: homeDir)
    }

    public func resolvedPaths() -> ObeliskResolvedPaths {
        paths
    }

    /// Releases cached prepared statements and SQLite page cache memory when
    /// the host app resigns active or hides.
    public func releaseMemory() {
        guard let conn = connection else { return }
        conn.clearStatements()
        _ = sqlite3_db_release_memory(conn.db)
    }

    /// Closes the current read-only connection so subsequent queries reopen
    /// `dbPath` and re-read `PRAGMA table_info`.
    public func invalidateConnection() {
        connection?.close()
        connection = nil
    }

    /// Drops the cached read-only handle immediately if `dbPath` was deleted or
    /// atomically replaced with a new inode (e.g. during `obelisk --build`).
    public func releaseStaleConnectionIfReplaced() {
        guard let conn = connection else { return }
        guard let stat = ObeliskPaths.posixStat(paths.dbPath),
              stat.isRegularFile,
              stat.dev == conn.dev,
              stat.ino == conn.ino
        else {
            conn.close()
            connection = nil
            return
        }
    }

    /// Tokenizes raw user input into up to 12 double-quoted Unicode letter/number
    /// FTS5 tokens (`[\p{L}\p{N}]+`), matching `packages/core/src/query.ts`.
    public static func buildSafeFtsQuery(_ rawText: String, separator: String = " ") -> String {
        var tokens: [String] = []
        var current = String.UnicodeScalarView()

        func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter,
                 .lowercaseLetter,
                 .titlecaseLetter,
                 .modifierLetter,
                 .otherLetter,
                 .decimalNumber,
                 .letterNumber,
                 .otherNumber:
                return true
            default:
                return false
            }
        }

        for scalar in rawText.unicodeScalars {
            if isLetterOrNumber(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                tokens.append(String(current))
                current.removeAll(keepingCapacity: true)
                if tokens.count >= 12 {
                    break
                }
            }
        }
        if !current.isEmpty && tokens.count < 12 {
            tokens.append(String(current))
        }

        return tokens.map { "\"\($0)\"" }.joined(separator: separator)
    }

    // MARK: - Bootstrap & Spotlight

    public func getBootstrap() throws -> SettingsBootstrap {
        let settings = ObeliskPaths.readSettings(settingsPath: paths.settingsPath)
        let spotlightExcluded = ObeliskPaths.isSpotlightExcluded(dataDir: paths.dataDir)
        let dbStat = ObeliskPaths.posixStat(paths.dbPath)
        let dbExists = dbStat?.isRegularFile == true
        let dbSize = dbExists ? (dbStat?.size ?? 0) : 0
        let walStat = ObeliskPaths.posixStat(paths.dbPath + "-wal")
        let walSize = (walStat?.isRegularFile == true) ? (walStat?.size ?? 0) : 0

        let pragmas: SqlitePragmas
        if let conn = try ensureConnection() {
            pragmas = readLivePragmas(conn: conn)
        } else {
            pragmas = SqlitePragmas(
                journal_mode: "none",
                busy_timeout: Self.defaultBusyTimeoutMs,
                cache_size: Self.defaultCacheSizeKiB,
                mmap_size: Self.defaultMmapSizeBytes,
                query_only: 1
            )
        }

        return SettingsBootstrap(
            layout: paths.layout,
            data_dir: paths.dataDir,
            config_dir: paths.configDir,
            db_path: paths.dbPath,
            db_exists: dbExists,
            db_size_bytes: dbSize,
            wal_size_bytes: walSize,
            settings_path: paths.settingsPath,
            writer_lock_path: paths.writerLockPath,
            spotlight_excluded: spotlightExcluded,
            editor_scheme: settings.editorScheme,
            sqlite_pragmas: pragmas,
            settings_error: settings.error
        )
    }

    public func setSpotlightExcluded(_ input: SpotlightInput) -> SpotlightResult {
        ObeliskPaths.setSpotlightExcluded(input.excluded, dataDir: paths.dataDir)
    }

    // MARK: - Facets

    public func queryFacets(_ input: FacetsInput) throws -> FacetsResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("sessions")
        else {
            return FacetsResult(
                sources: [],
                projects: [],
                total_sessions: 0,
                quiet_sessions: 0,
                active_memories: 0,
                archived_memories: 0
            )
        }

        let hasSourceCol = conn.schema.hasColumn("sessions", "source")
        let sourceExpr = hasSourceCol ? "COALESCE(source, 'claude')" : "'claude'"
        let filterBySource = !input.source.isEmpty && input.source != "all"

        // All distinct sources across corpus so source switcher pills stay complete.
        var sources: [String] = []
        try withStatement(
            conn: conn,
            sql: "SELECT DISTINCT \(sourceExpr) AS src FROM sessions WHERE \(sourceExpr) != '' ORDER BY src ASC;"
        ) { stmt in
            while try stepRow(stmt: stmt, sql: "facets.sources") {
                if let src = columnText(stmt, 0), !src.isEmpty {
                    sources.append(src)
                }
            }
        }

        // Projects grouped by `project` ordered by `last_active DESC`.
        let hasProjectCol = conn.schema.hasColumn("sessions", "project")
        let hasProjectPath = conn.schema.hasColumn("sessions", "project_path")
        let hasEndedAt = conn.schema.hasColumn("sessions", "ended_at")
        let hasStartedAt = conn.schema.hasColumn("sessions", "started_at")
        var projects: [ProjectFacet] = []

        if hasProjectCol {
            let lastActiveExpr: String
            if hasEndedAt && hasStartedAt {
                lastActiveExpr = "MAX(COALESCE(ended_at, started_at))"
            } else if hasStartedAt {
                lastActiveExpr = "MAX(started_at)"
            } else {
                lastActiveExpr = "NULL"
            }
            let projectPathExpr = hasProjectPath ? "MAX(project_path)" : "NULL"
            var projectWhere = "project IS NOT NULL AND project != ''"
            if filterBySource {
                projectWhere += " AND \(sourceExpr) = ?"
            }
            let projectSQL = """
                SELECT project, \(projectPathExpr) AS project_path, COUNT(*) AS session_count,
                       \(lastActiveExpr) AS last_active
                FROM sessions
                WHERE \(projectWhere)
                GROUP BY project
                ORDER BY last_active DESC, project ASC;
                """
            try withStatement(conn: conn, sql: projectSQL) { stmt in
                if filterBySource {
                    bindText(stmt, 1, input.source)
                }
                while try stepRow(stmt: stmt, sql: projectSQL) {
                    if let project = columnText(stmt, 0) {
                        projects.append(
                            ProjectFacet(
                                project: project,
                                project_path: columnText(stmt, 1),
                                session_count: columnInt(stmt, 2) ?? 0,
                                last_active: columnText(stmt, 3)
                            )
                        )
                    }
                }
            }
        }

        // Session totals & quiet count.
        var totalSessions = 0
        let totalSQL = filterBySource
            ? "SELECT COUNT(*) FROM sessions WHERE \(sourceExpr) = ?;"
            : "SELECT COUNT(*) FROM sessions;"
        try withStatement(conn: conn, sql: totalSQL) { stmt in
            if filterBySource {
                bindText(stmt, 1, input.source)
            }
            if try stepRow(stmt: stmt, sql: totalSQL) {
                totalSessions = columnInt(stmt, 0) ?? 0
            }
        }

        var quietSessions = 0
        if conn.schema.hasColumn("sessions", "title") {
            let quietSQL = filterBySource
                ? "SELECT COUNT(*) FROM sessions WHERE (title IS NULL OR title = '') AND \(sourceExpr) = ?;"
                : "SELECT COUNT(*) FROM sessions WHERE (title IS NULL OR title = '');"
            try withStatement(conn: conn, sql: quietSQL) { stmt in
                if filterBySource {
                    bindText(stmt, 1, input.source)
                }
                if try stepRow(stmt: stmt, sql: quietSQL) {
                    quietSessions = columnInt(stmt, 0) ?? 0
                }
            }
        }

        // Memory counts.
        var activeMemories = 0
        var archivedMemories = 0
        if conn.schema.hasTable("memories") {
            if conn.schema.hasColumn("memories", "deleted_at") {
                let activeSQL = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;"
                try withStatement(conn: conn, sql: activeSQL) { stmt in
                    if try stepRow(stmt: stmt, sql: activeSQL) {
                        activeMemories = columnInt(stmt, 0) ?? 0
                    }
                }
                let archivedSQL = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL;"
                try withStatement(conn: conn, sql: archivedSQL) { stmt in
                    if try stepRow(stmt: stmt, sql: archivedSQL) {
                        archivedMemories = columnInt(stmt, 0) ?? 0
                    }
                }
            } else {
                let allMemSQL = "SELECT COUNT(*) FROM memories;"
                try withStatement(conn: conn, sql: allMemSQL) { stmt in
                    if try stepRow(stmt: stmt, sql: allMemSQL) {
                        activeMemories = columnInt(stmt, 0) ?? 0
                    }
                }
            }
        }

        return FacetsResult(
            sources: sources,
            projects: projects,
            total_sessions: totalSessions,
            quiet_sessions: quietSessions,
            active_memories: activeMemories,
            archived_memories: archivedMemories
        )
    }

    // MARK: - Catalogue & FTS5 Search

    private enum BoundValue {
        case text(String)
        case int(Int)
    }

    public func queryCatalogue(_ input: CatalogueInput) throws -> CatalogueResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("sessions")
        else {
            return CatalogueResult(
                sessions: [],
                total_count: 0,
                quiet_count: 0,
                has_more: false
            )
        }

        let clampedLimit = input.limit <= 0 ? 60 : min(max(input.limit, 1), 200)
        let clampedOffset = max(0, input.offset)
        let trimmedQuery = input.query.trimmingCharacters(in: .whitespacesAndNewlines)

        let schema = conn.schema
        let sourceExpr = schema.hasColumn("sessions", "source") ? "COALESCE(s.source, 'claude')" : "'claude'"
        let titleCol = schema.hasColumn("sessions", "title") ? "s.title" : "NULL"
        let projectCol = schema.hasColumn("sessions", "project") ? "s.project" : "NULL"
        let branchCol = schema.hasColumn("sessions", "git_branch") ? "s.git_branch" : "NULL"

        var baseClauses: [String] = []
        var baseBindings: [BoundValue] = []

        if !input.source.isEmpty && input.source != "all" {
            baseClauses.append("\(sourceExpr) = ?")
            baseBindings.append(.text(input.source))
        }
        if !input.project.isEmpty && input.project != "all" {
            baseClauses.append("\(projectCol) = ?")
            baseBindings.append(.text(input.project))
        }

        var effectiveFtsQuery: String?
        if !trimmedQuery.isEmpty {
            effectiveFtsQuery = resolveEffectiveMessagesFtsQuery(conn: conn, rawQuery: trimmedQuery)
            if let ftsQuery = effectiveFtsQuery {
                let isMetaPred = schema.hasColumn("messages", "is_meta")
                    ? "COALESCE(m.is_meta, 0) = 0"
                    : "1 = 1"
                let visPred = schema.hasColumn("messages", "visibility")
                    ? "COALESCE(m.visibility, 'visible') = 'visible'"
                    : "1 = 1"
                baseClauses.append(
                    """
                    (catalogue_contains(\(titleCol), \(projectCol), \(branchCol), ?) = 1
                     OR s.id IN (
                       SELECT m.session_id
                       FROM messages_fts mf
                       JOIN messages m ON m.rowid = mf.rowid
                       WHERE messages_fts MATCH ?
                         AND \(isMetaPred)
                         AND \(visPred)
                     ))
                    """
                )
                baseBindings.append(.text(trimmedQuery))
                baseBindings.append(.text(ftsQuery))
            } else {
                baseClauses.append("catalogue_contains(\(titleCol), \(projectCol), \(branchCol), ?) = 1")
                baseBindings.append(.text(trimmedQuery))
            }
        }

        let quietPredicate = "(\(titleCol) IS NULL OR \(titleCol) = '')"
        let titledPredicate = "(\(titleCol) IS NOT NULL AND \(titleCol) != '')"
        let activeModePredicate = input.quiet ? quietPredicate : titledPredicate

        let quietClauses = baseClauses + [quietPredicate]
        let quietSQL = "SELECT COUNT(*) FROM sessions s WHERE " + quietClauses.joined(separator: " AND ") + ";"
        var quietCount = 0
        try withStatement(conn: conn, sql: quietSQL) { stmt in
            bindAll(stmt, baseBindings)
            if try stepRow(stmt: stmt, sql: quietSQL) {
                quietCount = columnInt(stmt, 0) ?? 0
            }
        }

        let totalCount: Int
        if input.quiet {
            totalCount = quietCount
        } else {
            let activeClauses = baseClauses + [activeModePredicate]
            let countSQL = "SELECT COUNT(*) FROM sessions s WHERE " + activeClauses.joined(separator: " AND ") + ";"
            var c = 0
            try withStatement(conn: conn, sql: countSQL) { stmt in
                bindAll(stmt, baseBindings)
                if try stepRow(stmt: stmt, sql: countSQL) {
                    c = columnInt(stmt, 0) ?? 0
                }
            }
            totalCount = c
        }

        let orderExpr: String
        if schema.hasColumn("sessions", "ended_at") && schema.hasColumn("sessions", "started_at") {
            orderExpr = "COALESCE(s.ended_at, s.started_at) DESC, s.id DESC"
        } else if schema.hasColumn("sessions", "started_at") {
            orderExpr = "s.started_at DESC, s.id DESC"
        } else {
            orderExpr = "s.id DESC"
        }

        let pageClauses = baseClauses + [activeModePredicate]
        let pageSQL = """
            SELECT s.id,
                   \(schema.expr(table: "sessions", alias: "s", column: "title")),
                   \(schema.expr(table: "sessions", alias: "s", column: "project")),
                   \(schema.expr(table: "sessions", alias: "s", column: "project_path")),
                   \(schema.expr(table: "sessions", alias: "s", column: "started_at")),
                   \(schema.expr(table: "sessions", alias: "s", column: "ended_at")),
                   \(schema.expr(table: "sessions", alias: "s", column: "git_branch")),
                   \(schema.expr(table: "sessions", alias: "s", column: "version")),
                   \(schema.hasColumn("sessions", "message_count") ? "COALESCE(s.message_count, 0)" : "0"),
                   \(schema.expr(table: "sessions", alias: "s", column: "jsonl_path")),
                   \(sourceExpr)
            FROM sessions s
            WHERE \(pageClauses.joined(separator: " AND "))
            ORDER BY \(orderExpr)
            LIMIT ? OFFSET ?;
            """

        var sessions: [SessionSummary] = []
        let pageBindings = baseBindings + [.int(clampedLimit), .int(clampedOffset)]
        try withStatement(conn: conn, sql: pageSQL) { stmt in
            bindAll(stmt, pageBindings)
            while try stepRow(stmt: stmt, sql: pageSQL) {
                sessions.append(decodeSessionSummary(stmt: stmt, ftsSnippet: nil))
            }
        }

        // Populate highest-ranked `fts_snippet` for FTS hits on the current page.
        if let ftsQuery = effectiveFtsQuery, !sessions.isEmpty {
            let snippets = try fetchMessagesFtsSnippets(
                conn: conn,
                ftsQuery: ftsQuery,
                sessionIds: sessions.map(\.id)
            )
            if !snippets.isEmpty {
                for idx in sessions.indices {
                    if let snippet = snippets[sessions[idx].id] {
                        sessions[idx].fts_snippet = snippet
                    }
                }
            }
        }

        let hasMore = (clampedOffset + sessions.count) < totalCount
        return CatalogueResult(
            sessions: sessions,
            total_count: totalCount,
            quiet_count: quietCount,
            has_more: hasMore
        )
    }

    // MARK: - Session & Subagent Detail Rows (ADR-0007 Raw Seam)

    public func querySessionRows(_ input: SessionRowsInput) throws -> SessionRowsResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("sessions")
        else {
            return SessionRowsResult()
        }

        let schema = conn.schema
        let sourceExpr = schema.hasColumn("sessions", "source") ? "COALESCE(s.source, 'claude')" : "'claude'"
        let sessionSQL = """
            SELECT s.id,
                   \(schema.expr(table: "sessions", alias: "s", column: "title")),
                   \(schema.expr(table: "sessions", alias: "s", column: "project")),
                   \(schema.expr(table: "sessions", alias: "s", column: "project_path")),
                   \(schema.expr(table: "sessions", alias: "s", column: "started_at")),
                   \(schema.expr(table: "sessions", alias: "s", column: "ended_at")),
                   \(schema.expr(table: "sessions", alias: "s", column: "git_branch")),
                   \(schema.expr(table: "sessions", alias: "s", column: "version")),
                   \(schema.hasColumn("sessions", "message_count") ? "COALESCE(s.message_count, 0)" : "0"),
                   \(schema.expr(table: "sessions", alias: "s", column: "jsonl_path")),
                   \(sourceExpr)
            FROM sessions s
            WHERE s.id = ?;
            """

        var sessionSummary: SessionSummary?
        try withStatement(conn: conn, sql: sessionSQL) { stmt in
            bindText(stmt, 1, input.sessionId)
            if try stepRow(stmt: stmt, sql: sessionSQL) {
                sessionSummary = decodeSessionSummary(stmt: stmt, ftsSnippet: nil)
            }
        }

        guard sessionSummary != nil else {
            return SessionRowsResult(session: nil)
        }

        var messages: [MessageRow] = []
        var totalVisibleMessages = 0
        var truncated = false

        let agentScopePred = schema.hasColumn("messages", "agent_id")
            ? "(m.agent_id IS NULL OR m.agent_id = m.session_id)"
            : "1 = 1"
        let visPred = schema.hasColumn("messages", "visibility")
            ? "COALESCE(m.visibility, 'visible') = 'visible'"
            : "1 = 1"

        if schema.hasTable("messages") {
            let countSQL = """
                SELECT COUNT(*)
                FROM messages m
                WHERE m.session_id = ?
                  AND \(agentScopePred)
                  AND \(visPred);
                """
            try withStatement(conn: conn, sql: countSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                if try stepRow(stmt: stmt, sql: countSQL) {
                    totalVisibleMessages = columnInt(stmt, 0) ?? 0
                }
            }

            let selectCols = messageSelectColumns(schema: schema, alias: "m")
            let orderCols = schema.hasColumn("messages", "timestamp")
                ? "m.timestamp ASC, m.uuid ASC"
                : "m.uuid ASC"

            if let limit = input.limit, limit > 0 {
                let msgSQL = """
                    SELECT \(selectCols)
                    FROM messages m
                    WHERE m.session_id = ?
                      AND \(agentScopePred)
                      AND \(visPred)
                    ORDER BY \(orderCols)
                    LIMIT ?;
                    """
                try withStatement(conn: conn, sql: msgSQL) { stmt in
                    bindText(stmt, 1, input.sessionId)
                    bindInt(stmt, 2, limit)
                    while try stepRow(stmt: stmt, sql: msgSQL) {
                        messages.append(decodeMessageRow(stmt: stmt))
                    }
                }
                truncated = totalVisibleMessages > messages.count
            } else {
                let msgSQL = """
                    SELECT \(selectCols)
                    FROM messages m
                    WHERE m.session_id = ?
                      AND \(agentScopePred)
                      AND \(visPred)
                    ORDER BY \(orderCols);
                    """
                try withStatement(conn: conn, sql: msgSQL) { stmt in
                    bindText(stmt, 1, input.sessionId)
                    while try stepRow(stmt: stmt, sql: msgSQL) {
                        messages.append(decodeMessageRow(stmt: stmt))
                    }
                }
                truncated = false
            }
        }

        // CRITICAL: `ORDER BY tc.rowid` preserves exact insertion order and prevents
        // SQLite from scanning `idx_tc_session_name` alphabetically by tool name.
        var toolCalls: [ToolCallRow] = []
        if schema.hasTable("messages") && schema.hasTable("tool_calls") {
            let tcCols = toolCallSelectColumns(schema: schema, alias: "tc")
            let tcSQL = """
                SELECT \(tcCols)
                FROM messages m
                CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
                WHERE m.session_id = ?
                  AND \(agentScopePred)
                  AND \(visPred)
                ORDER BY tc.rowid ASC;
                """
            try withStatement(conn: conn, sql: tcSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                while try stepRow(stmt: stmt, sql: tcSQL) {
                    toolCalls.append(decodeToolCallRow(stmt: stmt))
                }
            }
        }

        var toolResults: [ToolResultRow] = []
        if schema.hasTable("messages") && schema.hasTable("tool_results") {
            let trCols = toolResultSelectColumns(schema: schema, alias: "tr")
            let trSQL = """
                SELECT \(trCols)
                FROM messages m
                CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
                WHERE m.session_id = ?
                  AND \(agentScopePred)
                  AND \(visPred)
                ORDER BY tr.rowid ASC;
                """
            try withStatement(conn: conn, sql: trSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                while try stepRow(stmt: stmt, sql: trSQL) {
                    toolResults.append(decodeToolResultRow(stmt: stmt))
                }
            }
        }

        var subagents: [SubagentRow] = []
        if schema.hasTable("subagents") {
            let saSQL = """
                SELECT sa.agent_id,
                       \(schema.expr(table: "subagents", alias: "sa", column: "session_id")),
                       \(schema.expr(table: "subagents", alias: "sa", column: "parent_tool_use_id")),
                       \(schema.expr(table: "subagents", alias: "sa", column: "agent_type")),
                       \(schema.expr(table: "subagents", alias: "sa", column: "description")),
                       \(schema.expr(table: "subagents", alias: "sa", column: "duration_ms")),
                       \(schema.expr(table: "subagents", alias: "sa", column: "total_tokens"))
                FROM subagents sa
                WHERE sa.session_id = ?
                ORDER BY sa.rowid ASC;
                """
            try withStatement(conn: conn, sql: saSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                while try stepRow(stmt: stmt, sql: saSQL) {
                    subagents.append(
                        SubagentRow(
                            agent_id: columnText(stmt, 0) ?? "",
                            session_id: columnText(stmt, 1),
                            parent_tool_use_id: columnText(stmt, 2),
                            agent_type: columnText(stmt, 3),
                            description: columnText(stmt, 4),
                            duration_ms: columnInt(stmt, 5),
                            total_tokens: columnInt(stmt, 6)
                        )
                    )
                }
            }
        }

        var workflows: [WorkflowRow] = []
        if schema.hasTable("workflows") {
            let wfSQL = """
                SELECT wf.run_id,
                       \(schema.expr(table: "workflows", alias: "wf", column: "session_id")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "parent_tool_use_id")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "task_id")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "script")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "result_json")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "timestamp")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "agent_count")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "duration_ms")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "total_tokens")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "status")),
                       \(schema.expr(table: "workflows", alias: "wf", column: "workflow_name"))
                FROM workflows wf
                WHERE wf.session_id = ?
                ORDER BY wf.rowid ASC;
                """
            try withStatement(conn: conn, sql: wfSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                while try stepRow(stmt: stmt, sql: wfSQL) {
                    workflows.append(
                        WorkflowRow(
                            run_id: columnText(stmt, 0) ?? "",
                            session_id: columnText(stmt, 1),
                            parent_tool_use_id: columnText(stmt, 2),
                            task_id: columnText(stmt, 3),
                            script: columnText(stmt, 4),
                            result_json: columnText(stmt, 5),
                            timestamp: columnText(stmt, 6),
                            agent_count: columnInt(stmt, 7),
                            duration_ms: columnInt(stmt, 8),
                            total_tokens: columnInt(stmt, 9),
                            status: columnText(stmt, 10),
                            workflow_name: columnText(stmt, 11)
                        )
                    )
                }
            }
        }

        var workflowAgents: [WorkflowAgentRow] = []
        if schema.hasTable("workflow_agents") {
            var seenAgentRuns = Set<String>()
            let waSelect = """
                SELECT wa.agent_id,
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "run_id")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "session_id")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "agent_type")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "description")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "phase")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "label")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "model")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "state")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "duration_ms")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "tokens")),
                       \(schema.expr(table: "workflow_agents", alias: "wa", column: "tool_calls"))
                FROM workflow_agents wa
                """

            if schema.hasColumn("workflow_agents", "session_id") {
                let bySessionSQL = "\(waSelect) WHERE wa.session_id = ? ORDER BY wa.rowid ASC;"
                try withStatement(conn: conn, sql: bySessionSQL) { stmt in
                    bindText(stmt, 1, input.sessionId)
                    while try stepRow(stmt: stmt, sql: bySessionSQL) {
                        let row = decodeWorkflowAgentRow(stmt: stmt)
                        let dedupKey = "\(row.run_id ?? "")::\(row.agent_id)"
                        if seenAgentRuns.insert(dedupKey).inserted {
                            workflowAgents.append(row)
                        }
                    }
                }
            }
            if !workflows.isEmpty && schema.hasColumn("workflow_agents", "run_id") {
                let byRunSQL = "\(waSelect) WHERE wa.run_id = ? ORDER BY wa.rowid ASC;"
                for wf in workflows {
                    try withStatement(conn: conn, sql: byRunSQL) { stmt in
                        bindText(stmt, 1, wf.run_id)
                        while try stepRow(stmt: stmt, sql: byRunSQL) {
                            let row = decodeWorkflowAgentRow(stmt: stmt)
                            let dedupKey = "\(row.run_id ?? "")::\(row.agent_id)"
                            if seenAgentRuns.insert(dedupKey).inserted {
                                workflowAgents.append(row)
                            }
                        }
                    }
                }
            }
        }

        var summaries: [SummaryRow] = []
        if schema.hasTable("summaries") {
            let sumVisPred = schema.hasColumn("summaries", "visibility")
                ? "COALESCE(sm.visibility, 'visible') = 'visible'"
                : "1 = 1"
            let sumOrder = schema.hasColumn("summaries", "timestamp")
                ? "sm.timestamp ASC, sm.id ASC"
                : "sm.id ASC"
            let sumSQL = """
                SELECT sm.id,
                       \(schema.expr(table: "summaries", alias: "sm", column: "session_id")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "timestamp")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "source")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "content")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "visibility")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "input_tokens")),
                       \(schema.expr(table: "summaries", alias: "sm", column: "output_tokens"))
                FROM summaries sm
                WHERE sm.session_id = ?
                  AND \(sumVisPred)
                ORDER BY \(sumOrder);
                """
            try withStatement(conn: conn, sql: sumSQL) { stmt in
                bindText(stmt, 1, input.sessionId)
                while try stepRow(stmt: stmt, sql: sumSQL) {
                    summaries.append(
                        SummaryRow(
                            id: columnText(stmt, 0) ?? "",
                            session_id: columnText(stmt, 1),
                            timestamp: columnText(stmt, 2),
                            source: columnText(stmt, 3),
                            content: columnText(stmt, 4),
                            visibility: columnText(stmt, 5),
                            input_tokens: columnInt(stmt, 6),
                            output_tokens: columnInt(stmt, 7)
                        )
                    )
                }
            }
        }

        return SessionRowsResult(
            session: sessionSummary,
            messages: messages,
            tool_calls: toolCalls,
            tool_results: toolResults,
            subagents: subagents,
            workflows: workflows,
            workflow_agents: workflowAgents,
            summaries: summaries,
            total_visible_messages: totalVisibleMessages,
            truncated: truncated
        )
    }

    public func querySubagentRows(_ input: SubagentRowsInput) throws -> SubagentRowsResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("messages"),
              conn.schema.hasColumn("messages", "agent_id")
        else {
            return SubagentRowsResult(agent_id: input.agentId)
        }

        let schema = conn.schema
        let visPred = schema.hasColumn("messages", "visibility")
            ? "COALESCE(m.visibility, 'visible') = 'visible'"
            : "1 = 1"
        let orderCols = schema.hasColumn("messages", "timestamp")
            ? "m.timestamp ASC, m.uuid ASC"
            : "m.uuid ASC"

        var messages: [MessageRow] = []
        let msgSQL = """
            SELECT \(messageSelectColumns(schema: schema, alias: "m"))
            FROM messages m
            WHERE m.agent_id = ?
              AND \(visPred)
            ORDER BY \(orderCols);
            """
        try withStatement(conn: conn, sql: msgSQL) { stmt in
            bindText(stmt, 1, input.agentId)
            while try stepRow(stmt: stmt, sql: msgSQL) {
                messages.append(decodeMessageRow(stmt: stmt))
            }
        }

        var toolCalls: [ToolCallRow] = []
        if schema.hasTable("tool_calls") {
            let tcSQL = """
                SELECT \(toolCallSelectColumns(schema: schema, alias: "tc"))
                FROM messages m
                CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
                WHERE m.agent_id = ?
                  AND \(visPred)
                ORDER BY tc.rowid ASC;
                """
            try withStatement(conn: conn, sql: tcSQL) { stmt in
                bindText(stmt, 1, input.agentId)
                while try stepRow(stmt: stmt, sql: tcSQL) {
                    toolCalls.append(decodeToolCallRow(stmt: stmt))
                }
            }
        }

        var toolResults: [ToolResultRow] = []
        if schema.hasTable("tool_results") {
            let trSQL = """
                SELECT \(toolResultSelectColumns(schema: schema, alias: "tr"))
                FROM messages m
                CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
                WHERE m.agent_id = ?
                  AND \(visPred)
                ORDER BY tr.rowid ASC;
                """
            try withStatement(conn: conn, sql: trSQL) { stmt in
                bindText(stmt, 1, input.agentId)
                while try stepRow(stmt: stmt, sql: trSQL) {
                    toolResults.append(decodeToolResultRow(stmt: stmt))
                }
            }
        }

        return SubagentRowsResult(
            agent_id: input.agentId,
            messages: messages,
            tool_calls: toolCalls,
            tool_results: toolResults
        )
    }

    // MARK: - Memories (Stock 11-Column & Sync-Ready 13-Column Compatible)

    public func queryMemories(_ input: MemoriesInput) throws -> MemoriesResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("memories")
        else {
            return MemoriesResult(memories: [], active_count: 0, archived_count: 0)
        }

        let schema = conn.schema
        let hasBody = schema.hasColumn("memories", "body")
        let hasUpdatedAt = schema.hasColumn("memories", "updated_at")
        let hasDeletedAt = schema.hasColumn("memories", "deleted_at")
        let hasSessions = schema.hasTable("sessions") && schema.hasColumn("sessions", "title")

        var activeCount = 0
        var archivedCount = 0
        if hasDeletedAt {
            let activeSQL = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;"
            try withStatement(conn: conn, sql: activeSQL) { stmt in
                if try stepRow(stmt: stmt, sql: activeSQL) {
                    activeCount = columnInt(stmt, 0) ?? 0
                }
            }
            let archivedSQL = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL;"
            try withStatement(conn: conn, sql: archivedSQL) { stmt in
                if try stepRow(stmt: stmt, sql: archivedSQL) {
                    archivedCount = columnInt(stmt, 0) ?? 0
                }
            }
        } else {
            let allSQL = "SELECT COUNT(*) FROM memories;"
            try withStatement(conn: conn, sql: allSQL) { stmt in
                if try stepRow(stmt: stmt, sql: allSQL) {
                    activeCount = columnInt(stmt, 0) ?? 0
                }
            }
        }

        let clampedLimit = input.limit <= 0 ? 100 : min(max(input.limit, 1), 500)
        let trimmedQuery = input.query.trimmingCharacters(in: .whitespacesAndNewlines)

        let bodyExpr = hasBody ? "m.body" : "NULL"
        let updatedAtExpr: String
        if hasUpdatedAt && schema.hasColumn("memories", "created_at") {
            updatedAtExpr = "COALESCE(m.updated_at, m.created_at)"
        } else if hasUpdatedAt {
            updatedAtExpr = "m.updated_at"
        } else if schema.hasColumn("memories", "created_at") {
            updatedAtExpr = "m.created_at"
        } else {
            updatedAtExpr = "NULL"
        }

        var clauses: [String] = []
        var bindings: [BoundValue] = []

        if !input.includeArchived && hasDeletedAt {
            clauses.append("m.deleted_at IS NULL")
        }

        if !trimmedQuery.isEmpty {
            let pathCol = schema.hasColumn("memories", "path") ? "m.path" : "NULL"
            let summaryCol = schema.hasColumn("memories", "summary") ? "m.summary" : "NULL"
            if let ftsQuery = resolveEffectiveMemoriesFtsQuery(conn: conn, rawQuery: trimmedQuery) {
                clauses.append(
                    """
                    (memory_contains(\(pathCol), \(summaryCol), \(bodyExpr), ?) = 1
                     OR m.rowid IN (
                       SELECT mf.rowid FROM memories_fts mf WHERE memories_fts MATCH ?
                     ))
                    """
                )
                bindings.append(.text(trimmedQuery))
                bindings.append(.text(ftsQuery))
            } else {
                clauses.append("memory_contains(\(pathCol), \(summaryCol), \(bodyExpr), ?) = 1")
                bindings.append(.text(trimmedQuery))
            }
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let joinSQL = hasSessions ? "LEFT JOIN sessions s ON s.id = m.session_id" : ""
        let sessionTitleExpr = hasSessions ? "s.title" : "NULL"
        let orderExpr = schema.hasColumn("memories", "created_at")
            ? "COALESCE(\(updatedAtExpr), m.created_at) DESC, m.id DESC"
            : "m.id DESC"

        let sql = """
            SELECT m.id,
                   \(bodyExpr) AS body,
                   \(updatedAtExpr) AS updated_at,
                   \(schema.expr(table: "memories", alias: "m", column: "deleted_at")),
                   \(schema.expr(table: "memories", alias: "m", column: "deleted_reason")),
                   \(schema.expr(table: "memories", alias: "m", column: "session_id")),
                   \(sessionTitleExpr) AS session_title,
                   \(schema.expr(table: "memories", alias: "m", column: "project")),
                   \(schema.expr(table: "memories", alias: "m", column: "message_start")),
                   \(schema.expr(table: "memories", alias: "m", column: "message_end")),
                   \(schema.expr(table: "memories", alias: "m", column: "path")),
                   \(schema.expr(table: "memories", alias: "m", column: "anchors")),
                   \(schema.expr(table: "memories", alias: "m", column: "summary")),
                   \(schema.expr(table: "memories", alias: "m", column: "created_at"))
            FROM memories m
            \(joinSQL)
            \(whereSQL)
            ORDER BY \(orderExpr)
            LIMIT ?;
            """

        var memories: [MemoryRecord] = []
        let allBindings = bindings + [.int(clampedLimit)]
        try withStatement(conn: conn, sql: sql) { stmt in
            bindAll(stmt, allBindings)
            while try stepRow(stmt: stmt, sql: sql) {
                memories.append(
                    MemoryRecord(
                        id: columnText(stmt, 0) ?? "",
                        body: columnText(stmt, 1),
                        updated_at: columnText(stmt, 2),
                        deleted_at: columnText(stmt, 3),
                        deleted_reason: columnText(stmt, 4),
                        session_id: columnText(stmt, 5),
                        session_title: columnText(stmt, 6),
                        project: columnText(stmt, 7),
                        message_start: columnText(stmt, 8),
                        message_end: columnText(stmt, 9),
                        path: columnText(stmt, 10),
                        anchors: columnText(stmt, 11),
                        summary: columnText(stmt, 12),
                        created_at: columnText(stmt, 13)
                    )
                )
            }
        }

        return MemoriesResult(
            memories: memories,
            active_count: activeCount,
            archived_count: archivedCount
        )
    }

    public func readMemoryBody(_ input: MemoryBodyInput) throws -> MemoryBodyResult {
        guard let conn = try ensureConnection(),
              conn.schema.hasTable("memories")
        else {
            return MemoryBodyResult(id: input.id, body: nil, resolved_from: .missing)
        }

        guard let row = try lookupMemoryRow(conn: conn, memoryId: input.id) else {
            return MemoryBodyResult(id: input.id, body: nil, resolved_from: .missing)
        }

        if let inlineBody = row.body {
            return MemoryBodyResult(id: input.id, body: inlineBody, resolved_from: .inline)
        }

        guard let validated = try resolveValidatedMemoryFile(conn: conn, memory: row),
              let data = try? Data(contentsOf: URL(fileURLWithPath: validated.realFilePath)),
              data.count <= 4 * 1024 * 1024,
              let text = String(data: data, encoding: .utf8)
        else {
            return MemoryBodyResult(id: input.id, body: nil, resolved_from: .missing)
        }

        return MemoryBodyResult(id: input.id, body: text, resolved_from: .file)
    }

    // MARK: - Reveal & Editor Open Security Validation

    public func resolveRevealTarget(_ input: RevealPathInput) throws -> String {
        let trimmed = input.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ObeliskPathError.targetNotAllowed("Reveal path must not be empty")
        }

        // 1. Known Obelisk app storage paths.
        if trimmed.hasPrefix("/") {
            let normalized = ObeliskPaths.normalizePosixPath(trimmed)
            let knownAppPaths: Set<String> = [
                paths.dbPath,
                paths.dbPath + "-wal",
                paths.dbPath + "-shm",
                paths.settingsPath,
                paths.writerLockPath,
                paths.dataDir,
                paths.configDir,
                paths.recapDir,
                paths.legacyDir,
                paths.legacyDbPath,
                ObeliskPaths.spotlightMarkerPath(dataDir: paths.dataDir),
            ]
            if knownAppPaths.contains(normalized) {
                guard ObeliskPaths.posixPathExists(normalized) else {
                    throw ObeliskPathError.targetNotFound("Path does not exist on disk: \(normalized)")
                }
                return ObeliskPaths.posixRealpath(normalized) ?? normalized
            }
        }

        guard let conn = try ensureConnection() else {
            throw ObeliskPathError.targetNotAllowed("Database is not initialized; cannot authorize path: \(trimmed)")
        }

        // 2. Scoped per-session reveal.
        if let sessionId = input.sessionId, !sessionId.isEmpty {
            let sessionContext = try querySessionRootContext(conn: conn, sessionId: sessionId)
            if trimmed.hasPrefix("/") {
                let normalized = ObeliskPaths.normalizePosixPath(trimmed)
                if let jsonlPath = sessionContext.jsonlPath,
                   jsonlPath.hasPrefix("/"),
                   ObeliskPaths.normalizePosixPath(jsonlPath) == normalized {
                    guard ObeliskPaths.isRegularFile(normalized),
                          let real = ObeliskPaths.posixRealpath(normalized)
                    else {
                        throw ObeliskPathError.targetNotFound("Transcript file not found: \(normalized)")
                    }
                    return real
                }
                if let projectPath = sessionContext.projectPath,
                   projectPath.hasPrefix("/"),
                   ObeliskPaths.normalizePosixPath(projectPath) == normalized {
                    guard ObeliskPaths.posixPathExists(normalized),
                          let real = ObeliskPaths.posixRealpath(normalized)
                    else {
                        throw ObeliskPathError.targetNotFound("Project directory not found: \(normalized)")
                    }
                    return real
                }
            }

            if let resolved = ObeliskPaths.resolveFileReference(rawPath: trimmed, roots: sessionContext.roots) {
                return resolved
            }
            throw ObeliskPathError.targetNotAllowed(
                "Path is outside session \(sessionId) roots or does not exist: \(trimmed)"
            )
        }

        // 3. Unscoped reveal: only exact indexed `sessions.project_path`, `sessions.jsonl_path`,
        // or validated `memories.path` rows.
        guard trimmed.hasPrefix("/") else {
            throw ObeliskPathError.targetNotAllowed("Relative reveal path requires a sessionId: \(trimmed)")
        }
        let normalized = ObeliskPaths.normalizePosixPath(trimmed)

        if conn.schema.hasTable("sessions") {
            if conn.schema.hasColumn("sessions", "project_path") {
                let sql = "SELECT 1 FROM sessions WHERE project_path = ? LIMIT 1;"
                var matched = false
                try withStatement(conn: conn, sql: sql) { stmt in
                    bindText(stmt, 1, normalized)
                    matched = try stepRow(stmt: stmt, sql: sql)
                }
                if matched {
                    guard ObeliskPaths.posixPathExists(normalized),
                          let real = ObeliskPaths.posixRealpath(normalized)
                    else {
                        throw ObeliskPathError.targetNotFound("Project path not found: \(normalized)")
                    }
                    return real
                }
            }
            if conn.schema.hasColumn("sessions", "jsonl_path") {
                let sql = "SELECT 1 FROM sessions WHERE jsonl_path = ? LIMIT 1;"
                var matched = false
                try withStatement(conn: conn, sql: sql) { stmt in
                    bindText(stmt, 1, normalized)
                    matched = try stepRow(stmt: stmt, sql: sql)
                }
                if matched {
                    guard ObeliskPaths.isRegularFile(normalized),
                          let real = ObeliskPaths.posixRealpath(normalized)
                    else {
                        throw ObeliskPathError.targetNotFound("Transcript file not found: \(normalized)")
                    }
                    return real
                }
            }
        }

        if conn.schema.hasTable("memories") && conn.schema.hasColumn("memories", "path") {
            let sql = "SELECT id FROM memories WHERE path = ? LIMIT 1;"
            var matchedId: String?
            try withStatement(conn: conn, sql: sql) { stmt in
                bindText(stmt, 1, normalized)
                if try stepRow(stmt: stmt, sql: sql) {
                    matchedId = columnText(stmt, 0)
                }
            }
            if let matchedId,
               let memRow = try lookupMemoryRow(conn: conn, memoryId: matchedId),
               let validated = try resolveValidatedMemoryFile(conn: conn, memory: memRow) {
                return validated.realFilePath
            }
        }

        throw ObeliskPathError.targetNotAllowed("Path is not in Obelisk's reveal allowlist: \(trimmed)")
    }

    public func resolveOpenFileEditorURL(_ input: OpenFileRefInput) throws -> URL {
        let trimmed = input.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ObeliskPathError.targetNotAllowed("File reference path must not be empty")
        }

        let settings = ObeliskPaths.readSettings(settingsPath: paths.settingsPath)
        let scheme = settings.editorScheme

        // Case 1: Memory-scoped file reference (either the memory file itself or a relative link within its root).
        if let memoryId = input.memoryId, !memoryId.isEmpty {
            guard let conn = try ensureConnection(),
                  let memRow = try lookupMemoryRow(conn: conn, memoryId: memoryId),
                  let validated = try resolveValidatedMemoryFile(conn: conn, memory: memRow)
            else {
                throw ObeliskPathError.targetNotAllowed("Memory \(memoryId) has no validated local file root")
            }

            if trimmed.hasPrefix("/"),
               let memPath = memRow.path,
               ObeliskPaths.normalizePosixPath(trimmed) == ObeliskPaths.normalizePosixPath(memPath) {
                return try ObeliskPaths.buildEditorURL(
                    scheme: scheme,
                    filePath: validated.realFilePath,
                    line: input.line,
                    column: input.column
                )
            }

            if let parsed = ObeliskPaths.splitRelativeMemoryHref(trimmed) {
                let memDir = (validated.lexicalFilePath as NSString).deletingLastPathComponent
                let candidate = ObeliskPaths.joinPosixPath(memDir, parsed.path)
                if ObeliskPaths.isWithinRoot(candidate, root: validated.lexicalRoot),
                   let real = ObeliskPaths.posixRealpath(candidate),
                   ObeliskPaths.isWithinRoot(real, root: validated.realRoot),
                   ObeliskPaths.isRegularFile(real) {
                    return try ObeliskPaths.buildEditorURL(
                        scheme: scheme,
                        filePath: real,
                        line: input.line ?? parsed.line,
                        column: input.column
                    )
                }
            }

            if let inRoot = ObeliskPaths.resolveFileReference(
                rawPath: trimmed,
                roots: [validated.lexicalRoot]
            ) {
                return try ObeliskPaths.buildEditorURL(
                    scheme: scheme,
                    filePath: inRoot,
                    line: input.line,
                    column: input.column
                )
            }

            throw ObeliskPathError.targetNotAllowed(
                "File reference is outside memory \(memoryId) project root or is not a regular file: \(trimmed)"
            )
        }

        // Case 2: Per-session root allowlist (never corpus-wide!).
        if let sessionId = input.sessionId, !sessionId.isEmpty {
            guard let conn = try ensureConnection() else {
                throw ObeliskPathError.targetNotAllowed("Database is unavailable for session \(sessionId)")
            }
            let sessionContext = try querySessionRootContext(conn: conn, sessionId: sessionId)
            guard let resolved = ObeliskPaths.resolveFileReference(
                rawPath: trimmed,
                roots: sessionContext.roots
            ) else {
                throw ObeliskPathError.targetNotAllowed(
                    "File reference is outside session \(sessionId) roots or is not a regular file: \(trimmed)"
                )
            }
            return try ObeliskPaths.buildEditorURL(
                scheme: scheme,
                filePath: resolved,
                line: input.line,
                column: input.column
            )
        }

        // Case 3: Unscoped open — allow only `settings.json` if it exists as a regular file.
        if trimmed.hasPrefix("/"),
           ObeliskPaths.normalizePosixPath(trimmed) == paths.settingsPath,
           let realSettings = ObeliskPaths.posixRealpath(paths.settingsPath),
           ObeliskPaths.isRegularFile(realSettings) {
            return try ObeliskPaths.buildEditorURL(
                scheme: scheme,
                filePath: realSettings,
                line: input.line,
                column: input.column
            )
        }

        throw ObeliskPathError.targetNotAllowed(
            "Opening a transcript or memory file reference requires a sessionId or memoryId"
        )
    }

    // MARK: - Internal Connection, Pragmas & Helpers

    private func ensureConnection() throws -> SQLiteConnectionBox? {
        guard let stat = ObeliskPaths.posixStat(paths.dbPath),
              stat.isRegularFile
        else {
            connection?.close()
            connection = nil
            return nil
        }

        if let existing = connection {
            if existing.dev == stat.dev && existing.ino == stat.ino {
                return existing
            }
            existing.close()
            connection = nil
        }

        var rawDb: OpaquePointer?
        let readOnlyFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        var openRc = sqlite3_open_v2(paths.dbPath, &rawDb, readOnlyFlags, nil)
        if openRc == SQLITE_OK, let candidateDb = rawDb {
            // Verify the read-only handle can read `sqlite_master`. On macOS, a
            // standalone WAL-header `.sqlite` file whose `-wal`/`-shm` were removed
            // (e.g. atomic replace or copied backup) returns `SQLITE_CANTOPEN` under
            // `SQLITE_OPEN_READONLY` because `-shm` cannot be initialized read-only.
            var probeStmt: OpaquePointer?
            let probeRc = sqlite3_prepare_v2(
                candidateDb,
                "SELECT 1 FROM sqlite_master LIMIT 1;",
                -1,
                &probeStmt,
                nil
            )
            if let probeStmt {
                sqlite3_finalize(probeStmt)
            }
            if probeRc != SQLITE_OK {
                var rwDb: OpaquePointer?
                let rwRc = sqlite3_open_v2(
                    paths.dbPath,
                    &rwDb,
                    SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX,
                    nil
                )
                if rwRc == SQLITE_OK, let validRwDb = rwDb {
                    sqlite3_close_v2(candidateDb)
                    rawDb = validRwDb
                    openRc = SQLITE_OK
                } else if let rwDb {
                    sqlite3_close_v2(rwDb)
                }
            }
        }

        guard openRc == SQLITE_OK, let db = rawDb else {
            let msg = rawDb.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "code \(openRc)"
            if let rawDb {
                sqlite3_close_v2(rawDb)
            }
            throw ObeliskSQLiteError.openFailed("Unable to open SQLite database at \(paths.dbPath): \(msg)")
        }

        // Apply read-only WAL performance & bounded memory pragmas (`query_only = ON`
        // strictly forbids all SQL mutations even on the `-shm` recovery fallback).
        let pragmas = [
            "PRAGMA query_only = ON;",
            "PRAGMA busy_timeout = \(Self.defaultBusyTimeoutMs);",
            "PRAGMA cache_size = \(Self.defaultCacheSizeKiB);",
            "PRAGMA mmap_size = \(Self.defaultMmapSizeBytes);",
            "PRAGMA temp_store = MEMORY;",
        ]
        for pragma in pragmas {
            sqlite3_exec(db, pragma, nil, nil, nil)
        }

        // Register deterministic Unicode case-insensitive substring UDFs.
        let textRep = Int32(SQLITE_UTF8 | SQLITE_DETERMINISTIC)
        _ = sqlite3_create_function_v2(
            db,
            "catalogue_contains",
            4,
            textRep,
            nil,
            unicodeContains4UDF,
            nil,
            nil,
            nil
        )
        _ = sqlite3_create_function_v2(
            db,
            "memory_contains",
            4,
            textRep,
            nil,
            unicodeContains4UDF,
            nil,
            nil,
            nil
        )

        let capabilities = Self.inspectSchema(db: db)
        let box = SQLiteConnectionBox(
            db: db,
            dev: stat.dev,
            ino: stat.ino,
            schema: capabilities
        )
        connection = box
        return box
    }

    private static func inspectSchema(db: OpaquePointer) -> SchemaCapabilities {
        var tables = Set<String>()
        var masterStmt: OpaquePointer?
        let masterSQL = "SELECT name FROM sqlite_master WHERE type IN ('table', 'view');"
        if sqlite3_prepare_v2(db, masterSQL, -1, &masterStmt, nil) == SQLITE_OK, let stmt = masterStmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(stmt, 0) {
                    tables.insert(String(cString: ptr))
                }
            }
        }

        let inspectedTables = [
            "sessions",
            "messages",
            "tool_calls",
            "tool_results",
            "subagents",
            "workflows",
            "workflow_agents",
            "summaries",
            "memories",
        ]
        var columnsByTable: [String: Set<String>] = [:]
        for table in inspectedTables where tables.contains(table) {
            var cols = Set<String>()
            var infoStmt: OpaquePointer?
            let infoSQL = "PRAGMA table_info(\(table));"
            if sqlite3_prepare_v2(db, infoSQL, -1, &infoStmt, nil) == SQLITE_OK, let stmt = infoStmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let namePtr = sqlite3_column_text(stmt, 1) {
                        cols.insert(String(cString: namePtr))
                    }
                }
            }
            columnsByTable[table] = cols
        }

        return SchemaCapabilities(tables: tables, columnsByTable: columnsByTable)
    }

    private func readLivePragmas(conn: SQLiteConnectionBox) -> SqlitePragmas {
        let journalMode = querySingleText(conn: conn, sql: "PRAGMA journal_mode;") ?? "unknown"
        let busyTimeout = querySingleInt(conn: conn, sql: "PRAGMA busy_timeout;") ?? Self.defaultBusyTimeoutMs
        let cacheSize = querySingleInt(conn: conn, sql: "PRAGMA cache_size;") ?? Self.defaultCacheSizeKiB
        let mmapSize = querySingleInt64(conn: conn, sql: "PRAGMA mmap_size;") ?? Self.defaultMmapSizeBytes
        let queryOnly = querySingleInt(conn: conn, sql: "PRAGMA query_only;") ?? 1
        return SqlitePragmas(
            journal_mode: journalMode,
            busy_timeout: busyTimeout,
            cache_size: cacheSize,
            mmap_size: mmapSize,
            query_only: queryOnly
        )
    }

    private func querySingleText(conn: SQLiteConnectionBox, sql: String) -> String? {
        var result: String?
        try? withStatement(conn: conn, sql: sql, persistent: false) { stmt in
            if (try? stepRow(stmt: stmt, sql: sql)) == true {
                result = columnText(stmt, 0)
            }
        }
        return result
    }

    private func querySingleInt(conn: SQLiteConnectionBox, sql: String) -> Int? {
        var result: Int?
        try? withStatement(conn: conn, sql: sql, persistent: false) { stmt in
            if (try? stepRow(stmt: stmt, sql: sql)) == true {
                result = columnInt(stmt, 0)
            }
        }
        return result
    }

    private func querySingleInt64(conn: SQLiteConnectionBox, sql: String) -> Int64? {
        var result: Int64?
        try? withStatement(conn: conn, sql: sql, persistent: false) { stmt in
            if (try? stepRow(stmt: stmt, sql: sql)) == true {
                result = columnInt64(stmt, 0)
            }
        }
        return result
    }

    private func withStatement<R>(
        conn: SQLiteConnectionBox,
        sql: String,
        persistent: Bool = true,
        _ body: (OpaquePointer) throws -> R
    ) throws -> R {
        let stmt: OpaquePointer
        if persistent, let cached = conn.statements.removeValue(forKey: sql) {
            sqlite3_reset(cached)
            sqlite3_clear_bindings(cached)
            stmt = cached
        } else {
            var rawStmt: OpaquePointer?
            let prepFlags: UInt32 = persistent ? UInt32(SQLITE_PREPARE_PERSISTENT) : 0
            let rc = sqlite3_prepare_v3(conn.db, sql, -1, prepFlags, &rawStmt, nil)
            guard rc == SQLITE_OK, let prepared = rawStmt else {
                let errMsg = sqlite3_errmsg(conn.db).map { String(cString: $0) } ?? "code \(rc)"
                throw ObeliskSQLiteError.prepareFailed(sql: sql, message: errMsg)
            }
            stmt = prepared
        }

        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            if persistent && conn.statements[sql] == nil && conn.statements.count < Self.maxCachedStatements {
                conn.statements[sql] = stmt
            } else {
                sqlite3_finalize(stmt)
            }
        }

        return try body(stmt)
    }

    private func stepRow(
        stmt: OpaquePointer,
        sql: String
    ) throws -> Bool {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return true
        }
        if rc == SQLITE_DONE {
            return false
        }
        let errMsg = sqlite3_db_handle(stmt).flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "code \(rc)"
        throw ObeliskSQLiteError.stepFailed(sql: sql, message: errMsg)
    }

    // MARK: - FTS5 Query Probe & Safe Fallback

    private func resolveEffectiveMessagesFtsQuery(
        conn: SQLiteConnectionBox,
        rawQuery: String
    ) -> String? {
        guard conn.schema.hasTable("messages_fts") && conn.schema.hasTable("messages") else {
            return nil
        }
        let probeSQL = "SELECT 1 FROM messages_fts WHERE messages_fts MATCH ? LIMIT 1;"
        if probeFtsMatch(conn: conn, probeSQL: probeSQL, candidate: rawQuery) {
            return rawQuery
        }
        let safe = Self.buildSafeFtsQuery(rawQuery)
        guard !safe.isEmpty else { return nil }
        return probeFtsMatch(conn: conn, probeSQL: probeSQL, candidate: safe) ? safe : nil
    }

    private func resolveEffectiveMemoriesFtsQuery(
        conn: SQLiteConnectionBox,
        rawQuery: String
    ) -> String? {
        guard conn.schema.hasTable("memories_fts") else {
            return nil
        }
        let probeSQL = "SELECT 1 FROM memories_fts WHERE memories_fts MATCH ? LIMIT 1;"
        if probeFtsMatch(conn: conn, probeSQL: probeSQL, candidate: rawQuery) {
            return rawQuery
        }
        let safe = Self.buildSafeFtsQuery(rawQuery)
        guard !safe.isEmpty else { return nil }
        return probeFtsMatch(conn: conn, probeSQL: probeSQL, candidate: safe) ? safe : nil
    }

    private func probeFtsMatch(
        conn: SQLiteConnectionBox,
        probeSQL: String,
        candidate: String
    ) -> Bool {
        var rawStmt: OpaquePointer?
        guard sqlite3_prepare_v2(conn.db, probeSQL, -1, &rawStmt, nil) == SQLITE_OK,
              let stmt = rawStmt
        else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, candidate)
        let rc = sqlite3_step(stmt)
        return rc == SQLITE_ROW || rc == SQLITE_DONE
    }

    private func fetchMessagesFtsSnippets(
        conn: SQLiteConnectionBox,
        ftsQuery: String,
        sessionIds: [String]
    ) throws -> [String: String] {
        guard !sessionIds.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: sessionIds.count).joined(separator: ", ")
        let isMetaPred = conn.schema.hasColumn("messages", "is_meta")
            ? "COALESCE(m.is_meta, 0) = 0"
            : "1 = 1"
        let visPred = conn.schema.hasColumn("messages", "visibility")
            ? "COALESCE(m.visibility, 'visible') = 'visible'"
            : "1 = 1"

        let sql = """
            SELECT m.session_id,
                   snippet(messages_fts, 2, '', '', '…', 18) AS snip
            FROM messages_fts mf
            JOIN messages m ON m.rowid = mf.rowid
            WHERE messages_fts MATCH ?
              AND m.session_id IN (\(placeholders))
              AND \(isMetaPred)
              AND \(visPred)
            ORDER BY mf.rank;
            """

        var snippets: [String: String] = [:]
        // Transient statement since placeholder count varies with page count.
        try withStatement(conn: conn, sql: sql, persistent: false) { stmt in
            bindText(stmt, 1, ftsQuery)
            for (idx, sid) in sessionIds.enumerated() {
                bindText(stmt, Int32(idx + 2), sid)
            }
            while try stepRow(stmt: stmt, sql: sql) {
                if let sid = columnText(stmt, 0),
                   snippets[sid] == nil,
                   let snip = columnText(stmt, 1) {
                    snippets[sid] = snip
                }
            }
        }
        return snippets
    }

    // MARK: - Memory & Session Security Context Queries

    private struct RawMemoryLookup {
        let id: String
        let body: String?
        let path: String?
        let project: String?
        let sessionId: String?
    }

    private struct ValidatedMemoryFile {
        let lexicalFilePath: String
        let realFilePath: String
        let lexicalRoot: String
        let realRoot: String
    }

    private struct SessionRootContext {
        let projectPath: String?
        let jsonlPath: String?
        let roots: [String?]
    }

    private func lookupMemoryRow(
        conn: SQLiteConnectionBox,
        memoryId: String
    ) throws -> RawMemoryLookup? {
        guard !memoryId.isEmpty, memoryId.utf8.count <= 512 else { return nil }
        let schema = conn.schema
        let sql = """
            SELECT m.id,
                   \(schema.expr(table: "memories", alias: "m", column: "body")),
                   \(schema.expr(table: "memories", alias: "m", column: "path")),
                   \(schema.expr(table: "memories", alias: "m", column: "project")),
                   \(schema.expr(table: "memories", alias: "m", column: "session_id"))
            FROM memories m
            WHERE m.id = ?
            LIMIT 1;
            """
        var found: RawMemoryLookup?
        try withStatement(conn: conn, sql: sql) { stmt in
            bindText(stmt, 1, memoryId)
            if try stepRow(stmt: stmt, sql: sql) {
                found = RawMemoryLookup(
                    id: columnText(stmt, 0) ?? memoryId,
                    body: columnText(stmt, 1),
                    path: columnText(stmt, 2),
                    project: columnText(stmt, 3),
                    sessionId: columnText(stmt, 4)
                )
            }
        }
        return found
    }

    private func resolveValidatedMemoryFile(
        conn: SQLiteConnectionBox,
        memory: RawMemoryLookup
    ) throws -> ValidatedMemoryFile? {
        guard let rawPath = memory.path, rawPath.hasPrefix("/") else {
            return nil
        }
        let lexicalFile = ObeliskPaths.normalizePosixPath(rawPath)
        guard let realFile = ObeliskPaths.posixRealpath(lexicalFile),
              ObeliskPaths.isRegularFile(realFile)
        else {
            return nil
        }

        // 1. Conventional `<projectRoot>/.obelisk/memories/...` verified against indexed `sessions.project_path`.
        if let conventionalRoot = ObeliskPaths.conventionalMemoryProjectRoot(memoryFilePath: lexicalFile),
           let realRoot = ObeliskPaths.posixRealpath(conventionalRoot),
           ObeliskPaths.isWithinRoot(lexicalFile, root: conventionalRoot),
           ObeliskPaths.isWithinRoot(realFile, root: realRoot),
           try isIndexedProjectRoot(conn: conn, lexicalRoot: conventionalRoot, realRoot: realRoot) {
            return ValidatedMemoryFile(
                lexicalFilePath: lexicalFile,
                realFilePath: realFile,
                lexicalRoot: conventionalRoot,
                realRoot: realRoot
            )
        }

        // 2. Linked `memory.session_id` project_path (enforcing matching `project` when both set).
        if let sessionId = memory.sessionId,
           !sessionId.isEmpty,
           conn.schema.hasTable("sessions"),
           conn.schema.hasColumn("sessions", "project_path") {
            let projCol = conn.schema.hasColumn("sessions", "project") ? "project" : "NULL"
            let sql = "SELECT \(projCol), project_path FROM sessions WHERE id = ? LIMIT 1;"
            var sessionProject: String?
            var sessionProjectPath: String?
            try withStatement(conn: conn, sql: sql) { stmt in
                bindText(stmt, 1, sessionId)
                if try stepRow(stmt: stmt, sql: sql) {
                    sessionProject = columnText(stmt, 0)
                    sessionProjectPath = columnText(stmt, 1)
                }
            }
            let projectMatches = (memory.project == nil || sessionProject == nil || memory.project == sessionProject)
            if projectMatches,
               let projPath = sessionProjectPath,
               projPath.hasPrefix("/") {
                let lexRoot = ObeliskPaths.normalizePosixPath(projPath)
                if let realRoot = ObeliskPaths.posixRealpath(lexRoot),
                   ObeliskPaths.isWithinRoot(realFile, root: realRoot),
                   let matchedLex = findLexicalAncestor(of: lexicalFile, matchingRealRoot: realRoot) {
                    return ValidatedMemoryFile(
                        lexicalFilePath: lexicalFile,
                        realFilePath: realFile,
                        lexicalRoot: matchedLex,
                        realRoot: realRoot
                    )
                }
            }
        }

        // 3. Any indexed `sessions.project_path` matching `memory.project` (when session_id is absent).
        if conn.schema.hasTable("sessions") && conn.schema.hasColumn("sessions", "project_path") {
            var candidateRoots: [String] = []
            if let memProject = memory.project, !memProject.isEmpty, conn.schema.hasColumn("sessions", "project") {
                let sql = "SELECT DISTINCT project_path FROM sessions WHERE project = ? AND project_path IS NOT NULL;"
                try withStatement(conn: conn, sql: sql) { stmt in
                    bindText(stmt, 1, memProject)
                    while try stepRow(stmt: stmt, sql: sql) {
                        if let p = columnText(stmt, 0), p.hasPrefix("/") {
                            candidateRoots.append(ObeliskPaths.normalizePosixPath(p))
                        }
                    }
                }
            }
            for lexRoot in candidateRoots {
                if let realRoot = ObeliskPaths.posixRealpath(lexRoot),
                   ObeliskPaths.isWithinRoot(lexicalFile, root: lexRoot),
                   ObeliskPaths.isWithinRoot(realFile, root: realRoot) {
                    return ValidatedMemoryFile(
                        lexicalFilePath: lexicalFile,
                        realFilePath: realFile,
                        lexicalRoot: lexRoot,
                        realRoot: realRoot
                    )
                }
            }
        }

        // 4. Obelisk's own `dataDir` / `recapDir` storage root.
        for storageRoot in [paths.dataDir, paths.recapDir] {
            if let realRoot = ObeliskPaths.posixRealpath(storageRoot),
               ObeliskPaths.isWithinRoot(lexicalFile, root: storageRoot),
               ObeliskPaths.isWithinRoot(realFile, root: realRoot) {
                return ValidatedMemoryFile(
                    lexicalFilePath: lexicalFile,
                    realFilePath: realFile,
                    lexicalRoot: storageRoot,
                    realRoot: realRoot
                )
            }
        }

        return nil
    }

    private func isIndexedProjectRoot(
        conn: SQLiteConnectionBox,
        lexicalRoot: String,
        realRoot: String
    ) throws -> Bool {
        guard conn.schema.hasTable("sessions"),
              conn.schema.hasColumn("sessions", "project_path")
        else {
            return false
        }
        let fastSQL = "SELECT 1 FROM sessions WHERE project_path = ? OR project_path = ? LIMIT 1;"
        var exactHit = false
        try withStatement(conn: conn, sql: fastSQL) { stmt in
            bindText(stmt, 1, lexicalRoot)
            bindText(stmt, 2, realRoot)
            exactHit = try stepRow(stmt: stmt, sql: fastSQL)
        }
        if exactHit { return true }

        let allSQL = "SELECT DISTINCT project_path FROM sessions WHERE project_path IS NOT NULL;"
        var candidates: [String] = []
        try withStatement(conn: conn, sql: allSQL) { stmt in
            while try stepRow(stmt: stmt, sql: allSQL) {
                if let p = columnText(stmt, 0), p.hasPrefix("/") {
                    candidates.append(p)
                }
            }
        }
        for candidate in candidates {
            if let resolved = ObeliskPaths.posixRealpath(candidate), resolved == realRoot {
                return true
            }
        }
        return false
    }

    private func findLexicalAncestor(of filePath: String, matchingRealRoot realRoot: String) -> String? {
        var dir = (filePath as NSString).deletingLastPathComponent
        while !dir.isEmpty {
            if let canonical = ObeliskPaths.posixRealpath(dir), canonical == realRoot {
                return dir
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir { break }
            dir = parent
        }
        return nil
    }

    private func querySessionRootContext(
        conn: SQLiteConnectionBox,
        sessionId: String
    ) throws -> SessionRootContext {
        var projectPath: String?
        var jsonlPath: String?
        var roots: [String?] = []

        if conn.schema.hasTable("sessions") {
            let pExpr = conn.schema.expr(table: "sessions", alias: "s", column: "project_path")
            let jExpr = conn.schema.expr(table: "sessions", alias: "s", column: "jsonl_path")
            let sql = "SELECT \(pExpr), \(jExpr) FROM sessions s WHERE s.id = ? LIMIT 1;"
            try withStatement(conn: conn, sql: sql) { stmt in
                bindText(stmt, 1, sessionId)
                if try stepRow(stmt: stmt, sql: sql) {
                    projectPath = columnText(stmt, 0)
                    jsonlPath = columnText(stmt, 1)
                }
            }
        }

        if conn.schema.hasTable("messages") && conn.schema.hasColumn("messages", "cwd") {
            let visPred = conn.schema.hasColumn("messages", "visibility")
                ? "COALESCE(visibility, 'visible') = 'visible'"
                : "1 = 1"
            let cwdSQL = """
                SELECT DISTINCT cwd
                FROM messages
                WHERE session_id = ?
                  AND cwd IS NOT NULL
                  AND cwd != ''
                  AND \(visPred);
                """
            try withStatement(conn: conn, sql: cwdSQL) { stmt in
                bindText(stmt, 1, sessionId)
                while try stepRow(stmt: stmt, sql: cwdSQL) {
                    if let cwd = columnText(stmt, 0) {
                        roots.append(cwd)
                    }
                }
            }
        }

        if let projectPath {
            roots.append(projectPath)
        }
        return SessionRootContext(
            projectPath: projectPath,
            jsonlPath: jsonlPath,
            roots: roots
        )
    }

    // MARK: - Column Projections & Row Decoders

    private func messageSelectColumns(schema: SchemaCapabilities, alias: String) -> String {
        [
            "\(alias).uuid",
            schema.expr(table: "messages", alias: alias, column: "session_id"),
            schema.expr(table: "messages", alias: alias, column: "type"),
            schema.expr(table: "messages", alias: alias, column: "parent_uuid"),
            schema.expr(table: "messages", alias: alias, column: "timestamp"),
            schema.expr(table: "messages", alias: alias, column: "role"),
            schema.expr(table: "messages", alias: alias, column: "text"),
            schema.expr(table: "messages", alias: alias, column: "content_type"),
            schema.expr(table: "messages", alias: alias, column: "is_meta"),
            schema.expr(table: "messages", alias: alias, column: "visibility"),
            schema.expr(table: "messages", alias: alias, column: "model"),
            schema.expr(table: "messages", alias: alias, column: "is_sidechain"),
            schema.expr(table: "messages", alias: alias, column: "agent_id"),
            schema.expr(table: "messages", alias: alias, column: "input_tokens"),
            schema.expr(table: "messages", alias: alias, column: "output_tokens"),
            schema.expr(table: "messages", alias: alias, column: "cwd"),
            schema.expr(table: "messages", alias: alias, column: "skill"),
            schema.expr(table: "messages", alias: alias, column: "turn_duration_ms"),
            schema.expr(table: "messages", alias: alias, column: "source"),
            schema.expr(table: "messages", alias: alias, column: "harness_kind"),
        ].joined(separator: ", ")
    }

    private func toolCallSelectColumns(schema: SchemaCapabilities, alias: String) -> String {
        [
            "\(alias).id",
            schema.expr(table: "tool_calls", alias: alias, column: "message_uuid"),
            schema.expr(table: "tool_calls", alias: alias, column: "session_id"),
            schema.expr(table: "tool_calls", alias: alias, column: "name"),
            schema.expr(table: "tool_calls", alias: alias, column: "presentation"),
            schema.expr(table: "tool_calls", alias: alias, column: "input_json"),
            schema.expr(table: "tool_calls", alias: alias, column: "file_path"),
        ].joined(separator: ", ")
    }

    private func toolResultSelectColumns(schema: SchemaCapabilities, alias: String) -> String {
        [
            "\(alias).tool_use_id",
            schema.expr(table: "tool_results", alias: alias, column: "message_uuid"),
            schema.expr(table: "tool_results", alias: alias, column: "session_id"),
            schema.expr(table: "tool_results", alias: alias, column: "content"),
            schema.expr(table: "tool_results", alias: alias, column: "file_path"),
            schema.expr(table: "tool_results", alias: alias, column: "is_error"),
        ].joined(separator: ", ")
    }

    private func decodeSessionSummary(
        stmt: OpaquePointer,
        ftsSnippet: String?
    ) -> SessionSummary {
        SessionSummary(
            id: columnText(stmt, 0) ?? "",
            title: columnText(stmt, 1),
            project: columnText(stmt, 2),
            project_path: columnText(stmt, 3),
            started_at: columnText(stmt, 4),
            ended_at: columnText(stmt, 5),
            git_branch: columnText(stmt, 6),
            version: columnText(stmt, 7),
            message_count: columnInt(stmt, 8) ?? 0,
            jsonl_path: columnText(stmt, 9),
            source: columnText(stmt, 10) ?? "claude",
            fts_snippet: ftsSnippet
        )
    }

    private func decodeMessageRow(stmt: OpaquePointer) -> MessageRow {
        MessageRow(
            uuid: columnText(stmt, 0) ?? "",
            session_id: columnText(stmt, 1),
            type: columnText(stmt, 2),
            parent_uuid: columnText(stmt, 3),
            timestamp: columnText(stmt, 4),
            role: columnText(stmt, 5),
            text: columnText(stmt, 6),
            content_type: columnText(stmt, 7),
            is_meta: columnInt(stmt, 8),
            visibility: columnText(stmt, 9),
            model: columnText(stmt, 10),
            is_sidechain: columnInt(stmt, 11),
            agent_id: columnText(stmt, 12),
            input_tokens: columnInt(stmt, 13),
            output_tokens: columnInt(stmt, 14),
            cwd: columnText(stmt, 15),
            skill: columnText(stmt, 16),
            turn_duration_ms: columnInt(stmt, 17),
            source: columnText(stmt, 18),
            harness_kind: columnText(stmt, 19)
        )
    }

    private func decodeToolCallRow(stmt: OpaquePointer) -> ToolCallRow {
        ToolCallRow(
            id: columnText(stmt, 0) ?? "",
            message_uuid: columnText(stmt, 1),
            session_id: columnText(stmt, 2),
            name: columnText(stmt, 3),
            presentation: columnText(stmt, 4),
            input_json: columnText(stmt, 5),
            file_path: columnText(stmt, 6)
        )
    }

    private func decodeToolResultRow(stmt: OpaquePointer) -> ToolResultRow {
        ToolResultRow(
            tool_use_id: columnText(stmt, 0) ?? "",
            message_uuid: columnText(stmt, 1),
            session_id: columnText(stmt, 2),
            content: columnText(stmt, 3),
            file_path: columnText(stmt, 4),
            is_error: columnInt(stmt, 5)
        )
    }

    private func decodeWorkflowAgentRow(stmt: OpaquePointer) -> WorkflowAgentRow {
        WorkflowAgentRow(
            agent_id: columnText(stmt, 0) ?? "",
            run_id: columnText(stmt, 1),
            session_id: columnText(stmt, 2),
            agent_type: columnText(stmt, 3),
            description: columnText(stmt, 4),
            phase: columnText(stmt, 5),
            label: columnText(stmt, 6),
            model: columnText(stmt, 7),
            state: columnText(stmt, 8),
            duration_ms: columnInt(stmt, 9),
            tokens: columnInt(stmt, 10),
            tool_calls: columnInt(stmt, 11)
        )
    }

    // MARK: - SQLite Binding & Column Accessors

    private func bindAll(_ stmt: OpaquePointer, _ values: [BoundValue]) {
        for (idx, val) in values.enumerated() {
            let pos = Int32(idx + 1)
            switch val {
            case .text(let s):
                bindText(stmt, pos, s)
            case .int(let n):
                bindInt(stmt, pos, n)
            }
        }
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, sqliteTransient)
        }
    }

    private func bindInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int) {
        _ = sqlite3_bind_int64(stmt, index, sqlite3_int64(value))
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index)
        else {
            return nil
        }
        return String(cString: ptr)
    }

    private func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(stmt, index))
    }

    private func columnInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return Int64(sqlite3_column_int64(stmt, index))
    }
}
