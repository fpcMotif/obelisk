// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
#endif

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite)
import CSQLite
#endif

public enum ObeliskSQLiteError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case openFailed(path: String, code: Int32, message: String)
    case prepareFailed(sql: String, code: Int32, message: String)
    case stepFailed(sql: String, code: Int32, message: String)
    case execFailed(sql: String, code: Int32, message: String)

    public var description: String {
        switch self {
        case let .openFailed(path, code, message):
            return "Failed to open SQLite database read-only at \(path) (code \(code)): \(message)"
        case let .prepareFailed(sql, code, message):
            return "Failed to prepare SQLite query (code \(code)): \(message) [\(sql)]"
        case let .stepFailed(sql, code, message):
            return "Failed to step SQLite query (code \(code)): \(message) [\(sql)]"
        case let .execFailed(sql, code, message):
            return "Failed to execute SQLite pragma (code \(code)): \(message) [\(sql)]"
        }
    }

    public var errorDescription: String? {
        description
    }
}

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func catalogueContainsScalarFunction(
    _ context: OpaquePointer?,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard argc == 4, let argv else {
        sqlite3_result_int(context, 0)
        return
    }

    func readString(_ idx: Int) -> String? {
        guard let val = argv[idx], sqlite3_value_type(val) != SQLITE_NULL else {
            return nil
        }
        guard let ptr = sqlite3_value_text(val) else {
            return nil
        }
        return String(cString: ptr)
    }

    let rawQuery = readString(3) ?? ""
    let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if needle.isEmpty {
        sqlite3_result_int(context, 1)
        return
    }

    if let title = readString(0), title.lowercased().contains(needle) {
        sqlite3_result_int(context, 1)
        return
    }
    if let project = readString(1), project.lowercased().contains(needle) {
        sqlite3_result_int(context, 1)
        return
    }
    if let branch = readString(2), branch.lowercased().contains(needle) {
        sqlite3_result_int(context, 1)
        return
    }
    sqlite3_result_int(context, 0)
}

/// Pure read-only SQLite client for Stage 1 Obelisk Loom viewer.
///
/// Safety Guarantees (#3 Section 2.1):
/// - Opens `obelisk.sqlite` strictly with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` (never `SQLITE_OPEN_CREATE`).
/// - NEVER opens, creates, or locks `writer.lock.sqlite`.
/// - NEVER reads or writes `__app_heartbeat__` or `index_state`.
/// - Enforces `PRAGMA query_only = ON` and bounded cache/mmap pragmas.
public final class ObeliskDatabase {
    private static let maxDiskMemoryBodyBytes = 2 * 1_048_576

    public let paths: ObeliskPaths

    private var db: OpaquePointer?
    private var openedDev: UInt64 = 0
    private var openedIno: UInt64 = 0
    private var openedImmutable: Bool = false
    private var existingTables: Set<String> = []
    private var sessionColumns: Set<String> = []
    private var memoryColumns: Set<String> = []

    public var isOpen: Bool {
        db != nil
    }

    public var isImmutableConnection: Bool {
        openedImmutable
    }

    public init(paths: ObeliskPaths) {
        self.paths = paths
    }

    public convenience init(dbPath: String) {
        self.init(paths: ObeliskPaths.forExplicitDatabase(dbPath: dbPath))
    }

    deinit {
        close()
    }

    // MARK: - Connection Lifecycle & Replacement Detection

    public func openIfNeeded() throws -> Bool {
        if db != nil {
            return true
        }

        var st = stat()
        if stat(paths.dbPath, &st) != 0 {
            if errno == ENOENT {
                return false
            }
            // Non-existent parent component (ENOTDIR) also represents an uninitialized DB location.
            if errno == ENOTDIR {
                return false
            }
        } else if (st.st_mode & S_IFMT) != S_IFREG {
            return false
        }

        var rawHandle: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let openRc = sqlite3_open_v2(paths.dbPath, &rawHandle, openFlags, nil)
        if openRc != SQLITE_OK {
            let msg = rawHandle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unable to open"
            if let rawHandle {
                sqlite3_close_v2(rawHandle)
            }
            if (openRc & 0xFF) == SQLITE_CANTOPEN && !FileManager.default.fileExists(atPath: paths.dbPath) {
                return false
            }
            throw ObeliskSQLiteError.openFailed(path: paths.dbPath, code: openRc, message: msg)
        }

        guard var activeHandle = rawHandle else {
            return false
        }

        var usedImmutableFallback = false
        if let probeErrorCode = probeReadAccess(handle: activeHandle) {
            let baseCode = probeErrorCode & 0xFF
            let walPath = "\(paths.dbPath)-wal"
            let shmPath = "\(paths.dbPath)-shm"
            let walOrShmExists = FileManager.default.fileExists(atPath: walPath)
                || FileManager.default.fileExists(atPath: shmPath)

            if (baseCode == SQLITE_READONLY || baseCode == SQLITE_CANTOPEN) && !walOrShmExists {
                sqlite3_close_v2(activeHandle)
                var immutableHandle: OpaquePointer?
                let uri = Self.sqliteImmutableFileURI(forPath: paths.dbPath)
                let uriFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
                let uriRc = sqlite3_open_v2(uri, &immutableHandle, uriFlags, nil)
                guard uriRc == SQLITE_OK, let openedImm = immutableHandle else {
                    let msg = immutableHandle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) }
                        ?? "immutable fallback open failed"
                    if let immutableHandle {
                        sqlite3_close_v2(immutableHandle)
                    }
                    throw ObeliskSQLiteError.openFailed(path: paths.dbPath, code: uriRc, message: msg)
                }
                if let secondProbeCode = probeReadAccess(handle: openedImm) {
                    let msg = sqlite3_errmsg(openedImm).map { String(cString: $0) } ?? "immutable probe failed"
                    sqlite3_close_v2(openedImm)
                    throw ObeliskSQLiteError.openFailed(path: paths.dbPath, code: secondProbeCode, message: msg)
                }
                activeHandle = openedImm
                usedImmutableFallback = true
            } else {
                let msg = sqlite3_errmsg(activeHandle).map { String(cString: $0) } ?? "read probe failed"
                sqlite3_close_v2(activeHandle)
                throw ObeliskSQLiteError.openFailed(path: paths.dbPath, code: probeErrorCode, message: msg)
            }
        }

        do {
            try applyReadOnlyPragmas(handle: activeHandle)
            try registerCustomFunctions(handle: activeHandle)
        } catch {
            sqlite3_close_v2(activeHandle)
            throw error
        }

        var postStat = stat()
        if stat(paths.dbPath, &postStat) == 0 {
            openedDev = UInt64(truncatingIfNeeded: postStat.st_dev)
            openedIno = UInt64(truncatingIfNeeded: postStat.st_ino)
        } else {
            openedDev = UInt64(truncatingIfNeeded: st.st_dev)
            openedIno = UInt64(truncatingIfNeeded: st.st_ino)
        }

        self.db = activeHandle
        self.openedImmutable = usedImmutableFallback
        try inspectSchemaMetadata()
        return true
    }

    public func reopenIfReplaced() throws -> Bool {
        var st = stat()
        if stat(paths.dbPath, &st) != 0 {
            if isOpen {
                close()
                return true
            }
            return false
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            if isOpen {
                close()
                return true
            }
            return false
        }

        if !isOpen {
            return try openIfNeeded()
        }

        let currentDev = UInt64(truncatingIfNeeded: st.st_dev)
        let currentIno = UInt64(truncatingIfNeeded: st.st_ino)
        let walAppearedWhileImmutable = openedImmutable
            && FileManager.default.fileExists(atPath: "\(paths.dbPath)-wal")

        if currentDev != openedDev || currentIno != openedIno || walAppearedWhileImmutable {
            close()
            _ = try openIfNeeded()
            return true
        }
        return false
    }

    public func close() {
        if let handle = db {
            sqlite3_close_v2(handle)
        }
        db = nil
        openedDev = 0
        openedIno = 0
        openedImmutable = false
        existingTables.removeAll()
        sessionColumns.removeAll()
        memoryColumns.removeAll()
    }

    private func probeReadAccess(handle: OpaquePointer) -> Int32? {
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM sqlite_master LIMIT 1;"
        let prepRc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard prepRc == SQLITE_OK else {
            if let stmt { sqlite3_finalize(stmt) }
            return prepRc
        }
        defer { sqlite3_finalize(stmt) }
        let stepRc = sqlite3_step(stmt)
        if stepRc == SQLITE_ROW || stepRc == SQLITE_DONE {
            return nil
        }
        return stepRc
    }

    private func applyReadOnlyPragmas(handle: OpaquePointer) throws {
        let pragmas = [
            "PRAGMA busy_timeout = 250;",
            "PRAGMA cache_size = -16384;",
            "PRAGMA mmap_size = 67108864;",
            "PRAGMA temp_store = MEMORY;",
            "PRAGMA query_only = ON;",
        ]
        for sql in pragmas {
            var errMsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
            if rc != SQLITE_OK {
                let message = errMsg.map { String(cString: $0) } ?? "pragma error"
                if let errMsg { sqlite3_free(errMsg) }
                throw ObeliskSQLiteError.execFailed(sql: sql, code: rc, message: message)
            }
        }
    }

    private func registerCustomFunctions(handle: OpaquePointer) throws {
        let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC
        let rc = sqlite3_create_function_v2(
            handle,
            "catalogue_contains",
            4,
            flags,
            nil,
            catalogueContainsScalarFunction,
            nil,
            nil,
            nil
        )
        if rc != SQLITE_OK {
            let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "failed to register catalogue_contains"
            throw ObeliskSQLiteError.execFailed(sql: "CREATE FUNCTION catalogue_contains", code: rc, message: msg)
        }
    }

    private func inspectSchemaMetadata() throws {
        existingTables.removeAll()
        sessionColumns.removeAll()
        memoryColumns.removeAll()

        try withStatement("SELECT name FROM sqlite_master WHERE type IN ('table', 'view');") { stmt in
            while try stepRow(stmt, sql: "sqlite_master") {
                if let name = columnText(stmt, 0) {
                    existingTables.insert(name)
                }
            }
        }

        if existingTables.contains("sessions") {
            try withStatement("PRAGMA table_info(sessions);") { stmt in
                while try stepRow(stmt, sql: "PRAGMA table_info(sessions)") {
                    if let colName = columnText(stmt, 1) {
                        sessionColumns.insert(colName)
                    }
                }
            }
        }

        if existingTables.contains("memories") {
            try withStatement("PRAGMA table_info(memories);") { stmt in
                while try stepRow(stmt, sql: "PRAGMA table_info(memories)") {
                    if let colName = columnText(stmt, 1) {
                        memoryColumns.insert(colName)
                    }
                }
            }
        }
    }

    internal static func sqliteImmutableFileURI(forPath path: String) -> String {
        var encoded = [UInt8]()
        encoded.reserveCapacity(path.utf8.count + 16)
        let hex = Array("0123456789ABCDEF".utf8)
        for byte in path.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2F // /
                || byte == 0x2D // -
                || byte == 0x5F // _
                || byte == 0x2E // .
                || byte == 0x7E // ~
            if isUnreserved {
                encoded.append(byte)
            } else {
                encoded.append(0x25) // %
                encoded.append(hex[Int(byte >> 4)])
                encoded.append(hex[Int(byte & 0x0F)])
            }
        }
        let encodedPath = String(decoding: encoded, as: UTF8.self)
        return "file:\(encodedPath)?immutable=1"
    }

    // MARK: - Stats, Projects, Sources & Catalogue

    public func queryStats(source: String? = nil) throws -> ObeliskStats {
        guard try openIfNeeded() else { return ObeliskStats() }
        let normalizedSource = normalizeFilterValue(source)

        var totalSessions = 0
        var quietSessions = 0
        if existingTables.contains("sessions") {
            if let src = normalizedSource {
                let totalSql = "SELECT COUNT(*) FROM sessions WHERE COALESCE(source, 'claude') = ?;"
                try withStatement(totalSql, bindings: [.text(src)]) { stmt in
                    if try stepRow(stmt, sql: totalSql) {
                        totalSessions = columnInt(stmt, 0) ?? 0
                    }
                }
                let quietSql = "SELECT COUNT(*) FROM sessions WHERE COALESCE(source, 'claude') = ? AND (title IS NULL OR title = '');"
                try withStatement(quietSql, bindings: [.text(src)]) { stmt in
                    if try stepRow(stmt, sql: quietSql) {
                        quietSessions = columnInt(stmt, 0) ?? 0
                    }
                }
            } else {
                let totalSql = "SELECT COUNT(*) FROM sessions;"
                try withStatement(totalSql) { stmt in
                    if try stepRow(stmt, sql: totalSql) {
                        totalSessions = columnInt(stmt, 0) ?? 0
                    }
                }
                let quietSql = "SELECT COUNT(*) FROM sessions WHERE (title IS NULL OR title = '');"
                try withStatement(quietSql) { stmt in
                    if try stepRow(stmt, sql: quietSql) {
                        quietSessions = columnInt(stmt, 0) ?? 0
                    }
                }
            }
        }

        var activeMemories = 0
        var archivedMemories = 0
        if existingTables.contains("memories") {
            let activeSql = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;"
            try withStatement(activeSql) { stmt in
                if try stepRow(stmt, sql: activeSql) {
                    activeMemories = columnInt(stmt, 0) ?? 0
                }
            }
            let archivedSql = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL;"
            try withStatement(archivedSql) { stmt in
                if try stepRow(stmt, sql: archivedSql) {
                    archivedMemories = columnInt(stmt, 0) ?? 0
                }
            }
        }

        return ObeliskStats(
            totalSessions: totalSessions,
            quietSessions: quietSessions,
            activeMemories: activeMemories,
            archivedMemories: archivedMemories
        )
    }

    public func queryProjects(source: String? = nil) throws -> [ProjectSummary] {
        guard try openIfNeeded(), existingTables.contains("sessions") else { return [] }
        let normalizedSource = normalizeFilterValue(source)
        let sql: String
        let bindings: [SQLBinding]

        if let src = normalizedSource {
            sql = """
            SELECT project, project_path, COUNT(*) AS session_count,
                   MAX(COALESCE(ended_at, started_at)) AS last_active
            FROM sessions
            WHERE COALESCE(source, 'claude') = ? AND project IS NOT NULL
            GROUP BY project
            ORDER BY last_active DESC;
            """
            bindings = [.text(src)]
        } else {
            sql = """
            SELECT project, project_path, COUNT(*) AS session_count,
                   MAX(COALESCE(ended_at, started_at)) AS last_active
            FROM sessions
            WHERE project IS NOT NULL
            GROUP BY project
            ORDER BY last_active DESC;
            """
            bindings = []
        }

        var projects: [ProjectSummary] = []
        try withStatement(sql, bindings: bindings) { stmt in
            while try stepRow(stmt, sql: sql) {
                guard let proj = columnText(stmt, 0), !proj.isEmpty else { continue }
                let projPath = columnText(stmt, 1)
                let count = columnInt(stmt, 2) ?? 0
                let lastActive = columnText(stmt, 3)
                projects.append(
                    ProjectSummary(
                        id: proj,
                        projectPath: projPath,
                        sessionCount: count,
                        lastActive: lastActive
                    )
                )
            }
        }
        return projects
    }

    public func querySources() throws -> [String] {
        guard try openIfNeeded(), existingTables.contains("sessions") else { return [] }
        let sql = "SELECT DISTINCT COALESCE(source, 'claude') AS src FROM sessions ORDER BY src ASC;"
        var sources: [String] = []
        try withStatement(sql) { stmt in
            while try stepRow(stmt, sql: sql) {
                if let src = columnText(stmt, 0), !src.isEmpty {
                    sources.append(src)
                }
            }
        }
        return sources
    }

    public func queryCatalogue(
        source: String? = nil,
        project: String? = nil,
        filterText: String? = nil,
        sortDesc: Bool = true,
        limit: Int = 200,
        offset: Int = 0
    ) throws -> CatalogueResult {
        guard try openIfNeeded(), existingTables.contains("sessions") else {
            return CatalogueResult(totalCount: 0, quietCount: 0, hasMore: false, sessions: [], quietList: [])
        }

        let clampedLimit = max(1, min(limit, 1_000))
        let clampedOffset = max(0, offset)
        let normalizedSource = normalizeFilterValue(source)
        let normalizedProject = normalizeFilterValue(project)
        let normalizedQuery = filterText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let direction = sortDesc ? "DESC" : "ASC"
        let startedByExpr = sessionColumns.contains("started_by") ? "started_by" : "NULL AS started_by"

        func buildClauses(quiet: Bool) -> (whereSql: String, bindings: [SQLBinding]) {
            var clauses: [String] = []
            var bindings: [SQLBinding] = []

            if let src = normalizedSource {
                clauses.append("COALESCE(source, 'claude') = ?")
                bindings.append(.text(src))
            }
            if let proj = normalizedProject {
                clauses.append("project = ?")
                bindings.append(.text(proj))
            }
            if quiet {
                clauses.append("(title IS NULL OR title = '')")
            } else {
                clauses.append("title IS NOT NULL AND title != ''")
            }
            if !normalizedQuery.isEmpty {
                clauses.append("catalogue_contains(title, project, git_branch, ?)")
                bindings.append(.text(normalizedQuery))
            }
            return ("WHERE " + clauses.joined(separator: " AND "), bindings)
        }

        let normalFilter = buildClauses(quiet: false)
        var totalCount = 0
        let countNormalSql = "SELECT COUNT(*) FROM sessions \(normalFilter.whereSql);"
        try withStatement(countNormalSql, bindings: normalFilter.bindings) { stmt in
            if try stepRow(stmt, sql: countNormalSql) {
                totalCount = columnInt(stmt, 0) ?? 0
            }
        }

        let selectNormalSql = """
        SELECT id, title, project, project_path, started_at, ended_at, git_branch,
               version, message_count, jsonl_path, source, \(startedByExpr)
        FROM sessions
        \(normalFilter.whereSql)
        ORDER BY COALESCE(ended_at, started_at) \(direction), id \(direction)
        LIMIT ? OFFSET ?;
        """
        var normalBindings = normalFilter.bindings
        normalBindings.append(.int(Int64(clampedLimit)))
        normalBindings.append(.int(Int64(clampedOffset)))

        var sessions: [SessionSummary] = []
        try withStatement(selectNormalSql, bindings: normalBindings) { stmt in
            while try stepRow(stmt, sql: selectNormalSql) {
                sessions.append(readSessionSummaryRow(stmt))
            }
        }

        let quietFilter = buildClauses(quiet: true)
        var quietCount = 0
        let countQuietSql = "SELECT COUNT(*) FROM sessions \(quietFilter.whereSql);"
        try withStatement(countQuietSql, bindings: quietFilter.bindings) { stmt in
            if try stepRow(stmt, sql: countQuietSql) {
                quietCount = columnInt(stmt, 0) ?? 0
            }
        }

        var quietList: [SessionSummary] = []
        if quietCount > 0 {
            let selectQuietSql = """
            SELECT id, title, project, project_path, started_at, ended_at, git_branch,
                   version, message_count, jsonl_path, source, \(startedByExpr)
            FROM sessions
            \(quietFilter.whereSql)
            ORDER BY COALESCE(ended_at, started_at) \(direction), id \(direction)
            LIMIT ? OFFSET 0;
            """
            var quietBindings = quietFilter.bindings
            quietBindings.append(.int(Int64(clampedLimit)))
            try withStatement(selectQuietSql, bindings: quietBindings) { stmt in
                while try stepRow(stmt, sql: selectQuietSql) {
                    quietList.append(readSessionSummaryRow(stmt))
                }
            }
        }

        let hasMore = (clampedOffset + sessions.count) < totalCount
        return CatalogueResult(
            totalCount: totalCount,
            quietCount: quietCount,
            hasMore: hasMore,
            sessions: sessions,
            quietList: quietList
        )
    }

    // MARK: - Full-Text Transcript Search (messages_fts)

    public static func buildSafeFtsQuery(_ query: String, separator: String = " ") -> String {
        var tokens: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in query.unicodeScalars {
            let isLetterOrNumber = scalar.properties.isAlphabetic
                || scalar.properties.numericType != nil
                || Character(scalar).isLetter
                || Character(scalar).isNumber
            if isLetterOrNumber {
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
        return tokens
            .prefix(12)
            .map { "\"\($0)\"" }
            .joined(separator: separator)
    }

    public func buildSafeFtsQuery(_ query: String, separator: String = " ") -> String {
        Self.buildSafeFtsQuery(query, separator: separator)
    }

    public func searchMessages(
        query: String,
        source: String? = nil,
        project: String? = nil,
        limit: Int = 100
    ) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard try openIfNeeded(),
              existingTables.contains("messages_fts"),
              existingTables.contains("messages")
        else {
            return []
        }

        let clampedLimit = max(1, min(limit, 500))
        let normalizedSource = normalizeFilterValue(source)
        let normalizedProject = normalizeFilterValue(project)

        var filterClauses = [
            "mf.text MATCH ?",
            "COALESCE(m.is_meta, 0) = 0",
            "COALESCE(m.visibility, 'visible') = 'visible'",
        ]
        var extraBindings: [SQLBinding] = []
        if let proj = normalizedProject {
            filterClauses.append("s.project = ?")
            extraBindings.append(.text(proj))
        }
        if let src = normalizedSource {
            filterClauses.append("COALESCE(m.source, s.source, 'claude') = ?")
            extraBindings.append(.text(src))
        }

        let sql = """
        SELECT m.uuid, m.session_id,
               snippet(messages_fts, 2, '', '', '…', 24) AS snippet_text,
               m.text, m.role, m.type, m.timestamp, m.agent_id,
               COALESCE(m.source, s.source, 'claude') AS effective_source,
               s.title AS s_title, s.project AS s_project, s.project_path AS s_project_path,
               mf.rank AS rank
        FROM messages_fts mf
        JOIN messages m ON m.uuid = mf.uuid
        LEFT JOIN sessions s ON s.id = m.session_id
        WHERE \(filterClauses.joined(separator: " AND "))
        ORDER BY mf.rank
        LIMIT ?;
        """

        func executeMatch(_ matchExpression: String) throws -> [SearchHit] {
            var bindings: [SQLBinding] = [.text(matchExpression)]
            bindings.append(contentsOf: extraBindings)
            bindings.append(.int(Int64(clampedLimit)))

            var hits: [SearchHit] = []
            try withStatement(sql, bindings: bindings) { stmt in
                while try stepRow(stmt, sql: sql) {
                    let uuid = columnText(stmt, 0) ?? ""
                    let sessionId = columnText(stmt, 1) ?? ""
                    let snippet = columnText(stmt, 2)
                    let text = columnText(stmt, 3)
                    let role = columnText(stmt, 4) ?? columnText(stmt, 5)
                    let timestamp = columnText(stmt, 6)
                    let agentId = columnText(stmt, 7)
                    let effectiveSource = columnText(stmt, 8)
                    let sTitle = columnText(stmt, 9)
                    let sProject = columnText(stmt, 10)
                    let sProjectPath = columnText(stmt, 11)
                    let rank = columnDouble(stmt, 12) ?? 0.0
                    hits.append(
                        SearchHit(
                            messageUuid: uuid,
                            sessionId: sessionId,
                            sessionTitle: sTitle,
                            project: sProject,
                            projectPath: sProjectPath,
                            source: effectiveSource,
                            role: role,
                            snippet: snippet,
                            text: text,
                            timestamp: timestamp,
                            agentId: agentId,
                            rank: rank
                        )
                    )
                }
            }
            return hits
        }

        do {
            return try executeMatch(trimmed)
        } catch {
            let safeQuery = Self.buildSafeFtsQuery(trimmed, separator: " ")
            guard !safeQuery.isEmpty else { return [] }
            return (try? executeMatch(safeQuery)) ?? []
        }
    }

    // MARK: - Session Detail & Subagent Detail (#3 Section 4.2)

    public func loadSessionDetail(sessionId: String) throws -> AssembledSessionDetail? {
        guard !sessionId.isEmpty, try openIfNeeded(), existingTables.contains("sessions") else {
            return nil
        }

        guard let sessionRow = try querySessionRow(id: sessionId) else {
            return nil
        }

        var messages: [MessageRowInput] = []
        if existingTables.contains("messages") {
            let msgSql = """
            SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text, m.model,
                   m.is_sidechain, m.agent_id, m.input_tokens, m.output_tokens, m.cwd, m.skill, m.turn_duration_ms,
                   m.content_type, m.is_meta, m.visibility, m.source
            FROM messages m
            WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
              AND COALESCE(m.visibility, 'visible') = 'visible'
            ORDER BY m.timestamp, m.uuid;
            """
            try withStatement(msgSql, bindings: [.text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: msgSql) {
                    messages.append(readMessageRow(stmt))
                }
            }
        }

        var toolCalls: [ToolCallRowInput] = []
        if existingTables.contains("tool_calls") && existingTables.contains("messages") {
            let tcSql = """
            SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation, tc.input_json, tc.file_path
            FROM messages m
            CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
            WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
              AND COALESCE(m.visibility, 'visible') = 'visible'
              AND tc.session_id = ?
            ORDER BY tc.rowid;
            """
            try withStatement(tcSql, bindings: [.text(sessionId), .text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: tcSql) {
                    toolCalls.append(readToolCallRow(stmt))
                }
            }
        }

        var toolResults: [ToolResultRowInput] = []
        if existingTables.contains("tool_results") && existingTables.contains("messages") {
            let trSql = """
            SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content, tr.file_path, tr.is_error
            FROM messages m
            CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
            WHERE m.session_id = ? AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
              AND COALESCE(m.visibility, 'visible') = 'visible'
              AND tr.session_id = ?;
            """
            try withStatement(trSql, bindings: [.text(sessionId), .text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: trSql) {
                    toolResults.append(readToolResultRow(stmt))
                }
            }
        }

        var subagents: [SubagentRowInput] = []
        if existingTables.contains("subagents") {
            let saSql = """
            SELECT agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
            FROM subagents WHERE session_id = ?;
            """
            try withStatement(saSql, bindings: [.text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: saSql) {
                    var sa = SubagentRowInput(
                        agentId: columnText(stmt, 0) ?? "",
                        sessionId: columnText(stmt, 1),
                        parentToolUseId: columnText(stmt, 2),
                        agentType: columnText(stmt, 3),
                        description: columnText(stmt, 4),
                        durationMs: columnInt(stmt, 5),
                        totalTokens: columnInt(stmt, 6)
                    )
                    if sa.totalTokens == nil, existingTables.contains("messages") {
                        sa.totalTokens = try computeSubagentTokenFallback(agentId: sa.agentId)
                    }
                    subagents.append(sa)
                }
            }
        }

        var workflows: [WorkflowRowInput] = []
        var workflowAgents: [WorkflowAgentRowInput] = []
        if existingTables.contains("workflows") {
            let wfSql = """
            SELECT run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp,
                   agent_count, duration_ms, total_tokens, status, workflow_name
            FROM workflows WHERE session_id = ?;
            """
            try withStatement(wfSql, bindings: [.text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: wfSql) {
                    workflows.append(
                        WorkflowRowInput(
                            runId: columnText(stmt, 0) ?? "",
                            sessionId: columnText(stmt, 1),
                            parentToolUseId: columnText(stmt, 2),
                            taskId: columnText(stmt, 3),
                            script: columnText(stmt, 4),
                            resultJson: columnText(stmt, 5),
                            timestamp: columnText(stmt, 6),
                            agentCount: columnInt(stmt, 7),
                            durationMs: columnInt(stmt, 8),
                            totalTokens: columnInt(stmt, 9),
                            status: columnText(stmt, 10),
                            workflowName: columnText(stmt, 11)
                        )
                    )
                }
            }

            if existingTables.contains("workflow_agents") {
                let waSql = """
                SELECT agent_id, run_id, session_id, agent_type, description, phase, label, model,
                       state, duration_ms, tokens, tool_calls
                FROM workflow_agents WHERE run_id = ?;
                """
                for wf in workflows {
                    try withStatement(waSql, bindings: [.text(wf.runId)]) { stmt in
                        while try stepRow(stmt, sql: waSql) {
                            workflowAgents.append(
                                WorkflowAgentRowInput(
                                    agentId: columnText(stmt, 0) ?? "",
                                    runId: columnText(stmt, 1),
                                    sessionId: columnText(stmt, 2),
                                    agentType: columnText(stmt, 3),
                                    description: columnText(stmt, 4),
                                    phase: columnText(stmt, 5),
                                    label: columnText(stmt, 6),
                                    model: columnText(stmt, 7),
                                    state: columnText(stmt, 8),
                                    durationMs: columnInt(stmt, 9),
                                    tokens: columnInt(stmt, 10),
                                    toolCalls: columnInt(stmt, 11)
                                )
                            )
                        }
                    }
                }
            }
        }

        var summaries: [SummaryRowInput] = []
        if existingTables.contains("summaries") {
            let sumSql = """
            SELECT id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
            FROM summaries
            WHERE session_id = ? AND COALESCE(visibility, 'visible') = 'visible';
            """
            try withStatement(sumSql, bindings: [.text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: sumSql) {
                    summaries.append(
                        SummaryRowInput(
                            id: columnText(stmt, 0) ?? "",
                            sessionId: columnText(stmt, 1),
                            timestamp: columnText(stmt, 2),
                            source: columnText(stmt, 3),
                            content: columnText(stmt, 4),
                            visibility: columnText(stmt, 5),
                            inputTokens: columnInt(stmt, 6),
                            outputTokens: columnInt(stmt, 7)
                        )
                    )
                }
            }
        }

        return SessionDetailAssembler.assemble(
            session: sessionRow,
            messages: messages,
            toolCalls: toolCalls,
            toolResults: toolResults,
            subagents: subagents,
            workflows: workflows,
            workflowAgents: workflowAgents,
            summaries: summaries
        )
    }

    public func loadSubagentDetail(sessionId: String, agentId: String) throws -> AssembledSessionDetail? {
        guard !agentId.isEmpty, try openIfNeeded(), existingTables.contains("messages") else {
            return nil
        }

        let parentMeta = existingTables.contains("sessions") ? (try querySessionRow(id: sessionId)) : nil

        var agentDescription: String? = nil
        var foundSubagentRow = false
        if existingTables.contains("subagents") {
            let saSql = """
            SELECT description FROM subagents
            WHERE agent_id = ? AND (? = '' OR session_id = ?)
            LIMIT 1;
            """
            try withStatement(saSql, bindings: [.text(agentId), .text(sessionId), .text(sessionId)]) { stmt in
                if try stepRow(stmt, sql: saSql) {
                    foundSubagentRow = true
                    agentDescription = columnText(stmt, 0)
                }
            }
        }
        if agentDescription == nil, existingTables.contains("workflow_agents") {
            let waSql = "SELECT COALESCE(description, label) FROM workflow_agents WHERE agent_id = ? LIMIT 1;"
            try withStatement(waSql, bindings: [.text(agentId)]) { stmt in
                if try stepRow(stmt, sql: waSql) {
                    foundSubagentRow = true
                    agentDescription = columnText(stmt, 0)
                }
            }
        }

        var messages: [MessageRowInput] = []
        let msgSql = """
        SELECT m.uuid, m.session_id, m.type, m.parent_uuid, m.timestamp, m.role, m.text, m.model,
               m.is_sidechain, m.agent_id, m.input_tokens, m.output_tokens, m.cwd, m.skill, m.turn_duration_ms,
               m.content_type, m.is_meta, m.visibility, m.source
        FROM messages m
        WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
        ORDER BY m.timestamp, m.uuid;
        """
        try withStatement(msgSql, bindings: [.text(agentId)]) { stmt in
            while try stepRow(stmt, sql: msgSql) {
                messages.append(readMessageRow(stmt))
            }
        }

        if messages.isEmpty && !foundSubagentRow {
            return nil
        }

        var toolCalls: [ToolCallRowInput] = []
        if existingTables.contains("tool_calls") {
            let tcSql = """
            SELECT tc.id, tc.message_uuid, tc.session_id, tc.name, tc.presentation, tc.input_json, tc.file_path
            FROM tool_calls tc
            JOIN messages m ON m.uuid = tc.message_uuid
            WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible'
            ORDER BY tc.rowid;
            """
            try withStatement(tcSql, bindings: [.text(agentId)]) { stmt in
                while try stepRow(stmt, sql: tcSql) {
                    toolCalls.append(readToolCallRow(stmt))
                }
            }
        }

        var toolResults: [ToolResultRowInput] = []
        if existingTables.contains("tool_results") {
            let trSql = """
            SELECT tr.tool_use_id, tr.message_uuid, tr.session_id, tr.content, tr.file_path, tr.is_error
            FROM tool_results tr
            JOIN messages m ON m.uuid = tr.message_uuid
            WHERE m.agent_id = ? AND COALESCE(m.visibility, 'visible') = 'visible';
            """
            try withStatement(trSql, bindings: [.text(agentId)]) { stmt in
                while try stepRow(stmt, sql: trSql) {
                    toolResults.append(readToolResultRow(stmt))
                }
            }
        }

        return SessionDetailAssembler.assemble(
            session: nil,
            messages: messages,
            toolCalls: toolCalls,
            toolResults: toolResults,
            subagents: [],
            workflows: [],
            workflowAgents: [],
            summaries: [],
            isSubagent: true,
            parentSessionId: sessionId,
            agentId: agentId,
            agentDescription: agentDescription,
            parentSessionMeta: parentMeta
        )
    }

    private func computeSubagentTokenFallback(agentId: String) throws -> Int? {
        let sql = """
        SELECT SUM(COALESCE(input_tokens, 0) + COALESCE(output_tokens, 0)) AS t, COUNT(*) AS n
        FROM messages
        WHERE agent_id = ? AND (input_tokens IS NOT NULL OR output_tokens IS NOT NULL);
        """
        var total: Int? = nil
        try withStatement(sql, bindings: [.text(agentId)]) { stmt in
            if try stepRow(stmt, sql: sql) {
                let count = columnInt(stmt, 1) ?? 0
                if count > 0 {
                    total = columnInt(stmt, 0)
                }
            }
        }
        return total
    }

    // MARK: - Memories & Dynamic PRAGMA table_info(memories) Adaptation (#3 Section 5.2)

    public func queryMemories(
        view: String = "active",
        project: String? = nil,
        query: String? = nil
    ) throws -> MemoriesResult {
        guard try openIfNeeded(), existingTables.contains("memories") else {
            return MemoriesResult(activeCount: 0, archivedCount: 0, memories: [])
        }

        let normalizedProject = normalizeFilterValue(project)
        let normalizedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        let allRecords = try fetchMemoryRecords(memoryId: nil, includeSessionJoin: true)

        var activeCount = 0
        var archivedCount = 0
        for rec in allRecords {
            if let proj = normalizedProject, rec.project != proj {
                continue
            }
            if rec.isArchived {
                archivedCount += 1
            } else {
                activeCount += 1
            }
        }

        let filtered = allRecords.filter { rec in
            if view == "archived" {
                if !rec.isArchived { return false }
            } else if view != "all" {
                if rec.isArchived { return false }
            }
            if let proj = normalizedProject, rec.project != proj {
                return false
            }
            if !normalizedQuery.isEmpty {
                let inSummary = rec.summary?.lowercased().contains(normalizedQuery) == true
                let inPath = rec.path?.lowercased().contains(normalizedQuery) == true
                let inBody = rec.body?.lowercased().contains(normalizedQuery) == true
                let inProject = rec.project?.lowercased().contains(normalizedQuery) == true
                if !inSummary && !inPath && !inBody && !inProject {
                    return false
                }
            }
            return true
        }

        return MemoriesResult(
            activeCount: activeCount,
            archivedCount: archivedCount,
            memories: filtered
        )
    }

    public func loadMemoryDetail(memoryId: String) throws -> MemoryRecord? {
        guard !memoryId.isEmpty, try openIfNeeded(), existingTables.contains("memories") else {
            return nil
        }
        return try fetchMemoryRecords(memoryId: memoryId, includeSessionJoin: true).first
    }

    /// Loads memories directly from `memories` ONLY without joining `sessions`, for `MemorySyncSeam`.
    public func loadMemoriesForSync() throws -> [MemoryRecord] {
        guard try openIfNeeded(), existingTables.contains("memories") else {
            return []
        }
        return try fetchMemoryRecords(memoryId: nil, includeSessionJoin: false)
    }

    private func fetchMemoryRecords(memoryId: String?, includeSessionJoin: Bool) throws -> [MemoryRecord] {
        let bodyExpr = memoryColumns.contains("body") ? "m.body" : "NULL AS body"
        let updatedAtExpr = memoryColumns.contains("updated_at")
            ? "COALESCE(m.updated_at, m.deleted_at, m.created_at) AS updated_at"
            : "COALESCE(m.deleted_at, m.created_at) AS updated_at"
        let contentHashExpr = memoryColumns.contains("content_hash") ? "m.content_hash" : "NULL AS content_hash"
        let syncVersionExpr = memoryColumns.contains("sync_version") ? "m.sync_version" : "NULL AS sync_version"

        let joinClause: String
        let sessionTitleExpr: String
        if includeSessionJoin && existingTables.contains("sessions") {
            joinClause = "LEFT JOIN sessions s ON s.id = m.session_id"
            sessionTitleExpr = "s.title AS session_title"
        } else {
            joinClause = ""
            sessionTitleExpr = "NULL AS session_title"
        }

        var sql = """
        SELECT m.id, m.session_id, m.project, m.message_start, m.message_end, m.path, m.anchors,
               m.summary, m.created_at, m.deleted_at, m.deleted_reason, \(sessionTitleExpr),
               \(bodyExpr), \(updatedAtExpr), \(contentHashExpr), \(syncVersionExpr)
        FROM memories m
        \(joinClause)
        """
        var bindings: [SQLBinding] = []
        if let memoryId {
            sql += " WHERE m.id = ? LIMIT 1;"
            bindings.append(.text(memoryId))
        } else {
            sql += " ORDER BY m.created_at DESC, m.id DESC;"
        }

        var records: [MemoryRecord] = []
        try withStatement(sql, bindings: bindings) { stmt in
            while try stepRow(stmt, sql: sql) {
                let id = columnText(stmt, 0) ?? ""
                let sessionId = columnText(stmt, 1)
                let project = columnText(stmt, 2)
                let messageStart = columnText(stmt, 3)
                let messageEnd = columnText(stmt, 4)
                let filePath = columnText(stmt, 5)
                let anchorsJson = columnText(stmt, 6)
                let summary = columnText(stmt, 7)
                let createdAt = columnText(stmt, 8) ?? ""
                let deletedAt = columnText(stmt, 9)
                let deletedReason = columnText(stmt, 10)
                let sessionTitle = columnText(stmt, 11)
                let inlineBody = columnText(stmt, 12)
                let updatedAt = columnText(stmt, 13) ?? deletedAt ?? createdAt
                let sqlContentHash = columnText(stmt, 14)
                let syncVersion = columnInt64(stmt, 15)

                let resolvedBody: String?
                let bodySource: String
                if let inlineBody, !inlineBody.isEmpty {
                    resolvedBody = inlineBody
                    bodySource = "sqlite"
                } else if let filePath, !filePath.isEmpty {
                    if let diskText = Self.readDiskMemoryMarkdown(at: filePath) {
                        resolvedBody = diskText
                        bodySource = "disk"
                    } else {
                        resolvedBody = nil
                        bodySource = "missing"
                    }
                } else {
                    resolvedBody = nil
                    bodySource = "none"
                }

                let effectiveHash: String?
                if let sqlContentHash, !sqlContentHash.isEmpty {
                    effectiveHash = sqlContentHash
                } else if let resolvedBody {
                    effectiveHash = SHA256Hasher.hexDigest(of: resolvedBody)
                } else {
                    effectiveHash = nil
                }

                records.append(
                    MemoryRecord(
                        id: id,
                        sessionId: sessionId,
                        sessionTitle: sessionTitle,
                        project: project,
                        messageStart: messageStart,
                        messageEnd: messageEnd,
                        path: filePath,
                        anchorsJson: anchorsJson,
                        summary: summary,
                        body: resolvedBody,
                        bodySource: bodySource,
                        createdAt: createdAt,
                        updatedAt: updatedAt,
                        deletedAt: deletedAt,
                        deletedReason: deletedReason,
                        contentHash: effectiveHash,
                        syncVersion: syncVersion
                    )
                )
            }
        }

        return records
    }

    private static func readDiskMemoryMarkdown(at path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        guard st.st_size >= 0 && st.st_size <= maxDiskMemoryBodyBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Settings Snapshot & Allowlisted File Reference Resolution (#3 Section 6.1)

    public func loadSettingsSnapshot(
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> SettingsSnapshot {
        try loadSettingsSnapshot(env: env, platformIsMacOS: ObeliskPaths.defaultPlatformIsMacOS)
    }

    public func loadSettingsSnapshot(
        env: [String: String],
        platformIsMacOS: Bool
    ) throws -> SettingsSnapshot {
        let settingsResult = ObeliskPaths.readPersistedSettings(at: paths.settingsPath)
        let persisted = settingsResult.settings

        let dbSize = Self.regularFileSize(at: paths.dbPath)
        let walSize = Self.regularFileSize(at: "\(paths.dbPath)-wal")
        let dbExists = dbSize != nil
        let spotlightExcluded = FileManager.default.fileExists(atPath: paths.spotlightExclusionPath)
        let obeliskBin = ObeliskPaths.resolveObeliskBinary(env: env, homeDir: paths.homeDir) ?? ""

        var statsBySource: [String: (sessionCount: Int, lastIndexed: String)] = [:]
        var totalSessions = 0
        var activeMemories = 0

        if try openIfNeeded() {
            if existingTables.contains("sessions") {
                let perSourceSql = """
                SELECT COALESCE(source, 'claude') AS src,
                       COUNT(*) AS session_count,
                       MAX(started_at) AS last_indexed
                FROM sessions
                GROUP BY COALESCE(source, 'claude');
                """
                try withStatement(perSourceSql) { stmt in
                    while try stepRow(stmt, sql: perSourceSql) {
                        let src = columnText(stmt, 0) ?? "claude"
                        let cnt = columnInt(stmt, 1) ?? 0
                        let last = columnText(stmt, 2) ?? ""
                        statsBySource[src] = (sessionCount: cnt, lastIndexed: last)
                        totalSessions += cnt
                    }
                }
            }
            if existingTables.contains("memories") {
                let memSql = "SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;"
                try withStatement(memSql) { stmt in
                    if try stepRow(stmt, sql: memSql) {
                        activeMemories = columnInt(stmt, 0) ?? 0
                    }
                }
            }
        }

        let providers = ObeliskPaths.resolveProviderStatuses(
            paths: paths,
            settingsResult: settingsResult,
            statsBySource: statsBySource,
            env: env,
            platformIsMacOS: platformIsMacOS
        )

        let effectiveRecapDir: String
        if let customRecap = persisted.recapDir,
           let resolvedRecap = ObeliskPaths.configuredProviderPath(customRecap, homeDir: paths.homeDir)
        {
            effectiveRecapDir = resolvedRecap
        } else {
            effectiveRecapDir = paths.recapDir
        }

        return SettingsSnapshot(
            layout: paths.layout.rawValue,
            dbPath: paths.dbPath,
            dbExists: dbExists,
            dbSizeBytes: dbSize,
            walSizeBytes: walSize,
            dbSizeLabel: ObeliskFormatting.formatByteCount(dbSize),
            walSizeLabel: ObeliskFormatting.formatByteCount(walSize),
            configDir: paths.configDir,
            dataDir: paths.dataDir,
            settingsPath: paths.settingsPath,
            writerLockPath: paths.writerLockPath,
            recapDir: effectiveRecapDir,
            editorScheme: persisted.editorScheme,
            autoRefresh: persisted.autoRefresh,
            spotlightExcluded: spotlightExcluded,
            spotlightMarkerPath: paths.spotlightExclusionPath,
            obeliskBinPath: obeliskBin,
            totalSessions: totalSessions,
            activeMemories: activeMemories,
            settingsError: settingsResult.error,
            providers: providers
        )
    }

    public func resolveAllowlistedFileReference(
        sessionId: String?,
        memoryId: String?,
        rawTarget: String,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ResolvedFileReference? {
        let trimmedTarget = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty, trimmedTarget.count <= 2_048 else { return nil }
        for scalar in trimmedTarget.unicodeScalars {
            if scalar.value < 32 || scalar.value == 127 {
                return nil
            }
        }

        let scheme = ObeliskPaths.readPersistedSettings(at: paths.settingsPath).settings.editorScheme

        // Memory markdown relative link resolution (#3 Section 5.1 & memory-file-reference.ts)
        if let memoryId, !memoryId.isEmpty, (sessionId == nil || sessionId?.isEmpty == true) {
            return try resolveAllowlistedMemoryFileReference(
                memoryId: memoryId,
                rawHref: trimmedTarget,
                editorScheme: scheme
            )
        }

        guard let sessionId, !sessionId.isEmpty else {
            return nil
        }

        return try resolveAllowlistedSessionFileReference(
            sessionId: sessionId,
            rawTarget: trimmedTarget,
            editorScheme: scheme
        )
    }

    private func resolveAllowlistedSessionFileReference(
        sessionId: String,
        rawTarget: String,
        editorScheme: String
    ) throws -> ResolvedFileReference? {
        guard try openIfNeeded() else { return nil }

        guard let parsed = Self.parseFileTargetAndPosition(rawTarget) else {
            return nil
        }

        var rawRoots: [String] = []
        if existingTables.contains("sessions") {
            let sSql = "SELECT project_path FROM sessions WHERE id = ? LIMIT 1;"
            try withStatement(sSql, bindings: [.text(sessionId)]) { stmt in
                if try stepRow(stmt, sql: sSql), let pp = columnText(stmt, 0), !pp.isEmpty {
                    rawRoots.append(pp)
                }
            }
        }
        if existingTables.contains("messages") {
            let mSql = """
            SELECT DISTINCT cwd FROM messages
            WHERE session_id = ? AND cwd IS NOT NULL AND cwd != ''
              AND COALESCE(visibility, 'visible') = 'visible';
            """
            try withStatement(mSql, bindings: [.text(sessionId)]) { stmt in
                while try stepRow(stmt, sql: mSql) {
                    if let cwd = columnText(stmt, 0), !cwd.isEmpty {
                        rawRoots.append(cwd)
                    }
                }
            }
        }

        var lexicalRoots: [String] = []
        var canonicalRoots: [String] = []
        for root in rawRoots {
            let trimmed = root.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("/") else { continue }
            let norm = ObeliskPaths.normalizePosixPath(trimmed)
            if !lexicalRoots.contains(norm) {
                lexicalRoots.append(norm)
            }
            if let real = ObeliskPaths.resolveRealPath(norm), !canonicalRoots.contains(real) {
                canonicalRoots.append(real)
            }
        }
        let allowedRoots = Array(Set(lexicalRoots + canonicalRoots))
        guard !allowedRoots.isEmpty else { return nil }

        var candidates: [String] = []
        if parsed.path.hasPrefix("/") {
            candidates.append(ObeliskPaths.normalizePosixPath(parsed.path))
        }
        for base in lexicalRoots {
            let joined = ObeliskPaths.joinPosix(base, "./" + parsed.path)
            if !candidates.contains(joined) {
                candidates.append(joined)
            }
        }

        let effectiveCanonicalRoots = canonicalRoots.isEmpty ? lexicalRoots : canonicalRoots
        for candidate in candidates {
            guard Self.isPathWithinAnyRoot(candidate, roots: allowedRoots) else { continue }
            guard let realFile = ObeliskPaths.resolveRealPath(candidate) else { continue }
            guard Self.isPathWithinAnyRoot(realFile, roots: effectiveCanonicalRoots) else { continue }
            guard Self.isRegularFile(at: realFile) else { continue }
            return ResolvedFileReference(
                filePath: realFile,
                line: parsed.line,
                column: parsed.column,
                editorScheme: editorScheme
            )
        }
        return nil
    }

    private func resolveAllowlistedMemoryFileReference(
        memoryId: String,
        rawHref: String,
        editorScheme: String
    ) throws -> ResolvedFileReference? {
        guard memoryId.count <= 512,
              try openIfNeeded(),
              existingTables.contains("memories")
        else {
            return nil
        }

        guard let parsed = Self.parseRelativeMemoryHref(rawHref) else {
            return nil
        }

        var memPath: String? = nil
        var memProject: String? = nil
        var memSessionId: String? = nil
        let mSql = "SELECT path, project, session_id FROM memories WHERE id = ? LIMIT 1;"
        try withStatement(mSql, bindings: [.text(memoryId)]) { stmt in
            if try stepRow(stmt, sql: mSql) {
                memPath = columnText(stmt, 0)
                memProject = columnText(stmt, 1)
                memSessionId = columnText(stmt, 2)
            }
        }

        guard let memPath, memPath.hasPrefix("/") else { return nil }
        let normalizedMemoryPath = ObeliskPaths.normalizePosixPath(memPath)
        guard let realMemory = ObeliskPaths.resolveRealPath(normalizedMemoryPath),
              Self.isRegularFile(at: realMemory)
        else {
            return nil
        }

        var context: (memoryPath: String, root: String, lexicalRoot: String)? = nil

        if let conventionalRoot = Self.findConventionalMemoryRoot(for: normalizedMemoryPath),
           let realConventional = ObeliskPaths.resolveRealPath(conventionalRoot),
           Self.isPathWithinRoot(realMemory, root: realConventional),
           try isIndexedProjectRoot(lexicalRoot: conventionalRoot, canonicalRoot: realConventional)
        {
            context = (normalizedMemoryPath, realConventional, conventionalRoot)
        } else if let sid = memSessionId, !sid.isEmpty, existingTables.contains("sessions") {
            var sessProject: String? = nil
            var sessProjectPath: String? = nil
            let sSql = "SELECT project, project_path FROM sessions WHERE id = ? LIMIT 1;"
            try withStatement(sSql, bindings: [.text(sid)]) { stmt in
                if try stepRow(stmt, sql: sSql) {
                    sessProject = columnText(stmt, 0)
                    sessProjectPath = columnText(stmt, 1)
                }
            }
            if let spp = sessProjectPath, spp.hasPrefix("/") {
                let projectMatches = (memProject == nil || sessProject == nil || memProject == sessProject)
                if projectMatches,
                   let realRoot = ObeliskPaths.resolveRealPath(spp),
                   Self.isPathWithinRoot(realMemory, root: realRoot),
                   let lexicalRoot = Self.findLexicalAncestorMatchingRealRoot(
                       fromFile: normalizedMemoryPath,
                       canonicalRoot: realRoot
                   )
                {
                    context = (normalizedMemoryPath, realRoot, lexicalRoot)
                }
            }
        }

        guard let context else { return nil }
        let memoryDir = ObeliskPaths.dirnamePosix(context.memoryPath)
        let candidate = ObeliskPaths.joinPosix(memoryDir, parsed.path)
        guard Self.isPathWithinRoot(candidate, root: context.lexicalRoot),
              let realTarget = ObeliskPaths.resolveRealPath(candidate),
              Self.isPathWithinRoot(realTarget, root: context.root),
              Self.isRegularFile(at: realTarget)
        else {
            return nil
        }

        return ResolvedFileReference(
            filePath: realTarget,
            line: parsed.line,
            column: nil,
            editorScheme: editorScheme
        )
    }

    private func isIndexedProjectRoot(lexicalRoot: String, canonicalRoot: String) throws -> Bool {
        guard existingTables.contains("sessions") else { return false }
        let directSql = "SELECT 1 FROM sessions WHERE project_path = ? OR project_path = ? LIMIT 1;"
        var directHit = false
        try withStatement(directSql, bindings: [.text(lexicalRoot), .text(canonicalRoot)]) { stmt in
            if try stepRow(stmt, sql: directSql) {
                directHit = true
            }
        }
        if directHit { return true }

        let allSql = "SELECT DISTINCT project_path FROM sessions WHERE project_path IS NOT NULL;"
        var candidates: [String] = []
        try withStatement(allSql) { stmt in
            while try stepRow(stmt, sql: allSql) {
                if let p = columnText(stmt, 0), p.hasPrefix("/") {
                    candidates.append(p)
                }
            }
        }
        for candidate in candidates {
            if let real = ObeliskPaths.resolveRealPath(candidate), real == canonicalRoot {
                return true
            }
        }
        return false
    }

    private static func findConventionalMemoryRoot(for memoryPath: String) -> String? {
        var dir = ObeliskPaths.dirnamePosix(memoryPath)
        while true {
            let base = dir.split(separator: "/").last.map(String.init) ?? ""
            let parent = ObeliskPaths.dirnamePosix(dir)
            let parentBase = parent.split(separator: "/").last.map(String.init) ?? ""
            if base == "memories" && parentBase == ".obelisk" {
                return ObeliskPaths.dirnamePosix(parent)
            }
            if parent == dir {
                return nil
            }
            dir = parent
        }
    }

    private static func findLexicalAncestorMatchingRealRoot(fromFile filePath: String, canonicalRoot: String) -> String? {
        var dir = ObeliskPaths.dirnamePosix(filePath)
        while true {
            if let real = ObeliskPaths.resolveRealPath(dir), real == canonicalRoot {
                return dir
            }
            let parent = ObeliskPaths.dirnamePosix(dir)
            if parent == dir {
                return nil
            }
            dir = parent
        }
    }

    private static func parseFileTargetAndPosition(
        _ rawTarget: String
    ) -> (path: String, line: Int?, column: Int?)? {
        let lower = rawTarget.lowercased()
        let blockedSchemes = [
            "http://", "https://", "mailto:", "javascript:", "vbscript:", "data:", "blob:", "tel:", "about:",
        ]
        for prefix in blockedSchemes where lower.hasPrefix(prefix) {
            return nil
        }

        var working = rawTarget
        if lower.hasPrefix("file://") {
            guard let url = URL(string: rawTarget), url.isFileURL else { return nil }
            working = url.path
            if let fragment = url.fragment, !fragment.isEmpty {
                working += "#\(fragment)"
            }
        }

        var line: Int? = nil
        var column: Int? = nil

        if let hashIdx = working.firstIndex(of: "#") {
            let frag = String(working[working.index(after: hashIdx)...])
            working = String(working[..<hashIdx])
            if frag.hasPrefix("L") || frag.hasPrefix("l") {
                let rest = frag.dropFirst()
                let mainPart = rest.split(separator: "-").first.map(String.init) ?? ""
                let cParts = mainPart.split(whereSeparator: { $0 == "C" || $0 == "c" })
                if let firstNum = cParts.first.flatMap({ Int($0) }), firstNum > 0 {
                    line = firstNum
                    if cParts.count > 1, let colNum = Int(cParts[1]), colNum > 0 {
                        column = colNum
                    }
                }
            }
        }

        if let qIdx = working.firstIndex(of: "?") {
            working = String(working[..<qIdx])
        }

        if line == nil {
            let colonParts = working.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if colonParts.count >= 3,
               let lastNum = Int(colonParts[colonParts.count - 1]), lastNum > 0,
               let prevNum = Int(colonParts[colonParts.count - 2]), prevNum > 0
            {
                working = colonParts.dropLast(2).joined(separator: ":")
                line = prevNum
                column = lastNum
            } else if colonParts.count >= 2,
                      let lastNum = Int(colonParts[colonParts.count - 1]), lastNum > 0
            {
                working = colonParts.dropLast(1).joined(separator: ":")
                line = lastNum
            }
        }

        let decoded = working.removingPercentEncoding ?? working
        let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.contains("\\") else { return nil }
        return (path: cleaned, line: line, column: column)
    }

    private static func parseRelativeMemoryHref(_ rawHref: String) -> (path: String, line: Int?)? {
        guard !rawHref.isEmpty,
              !rawHref.hasPrefix("/"),
              !rawHref.hasPrefix("#"),
              !rawHref.hasPrefix("?"),
              !rawHref.contains("\\"),
              !rawHref.contains("?")
        else {
            return nil
        }

        let lower = rawHref.lowercased()
        let knownSchemes = [
            "http:", "https:", "ftp:", "ftps:", "file:", "mailto:", "tel:",
            "callto:", "sms:", "cid:", "xmpp:", "matrix:", "data:", "blob:",
            "javascript:", "vbscript:",
        ]
        for scheme in knownSchemes where lower.hasPrefix(scheme) {
            return nil
        }

        var working = rawHref
        var line: Int? = nil

        if let hashIdx = working.firstIndex(of: "#") {
            let frag = String(working[working.index(after: hashIdx)...])
            working = String(working[..<hashIdx])
            if frag.hasPrefix("L") || frag.hasPrefix("l") {
                let digits = frag.dropFirst().prefix(while: \.isNumber)
                if let parsedLine = Int(digits), parsedLine > 0 {
                    line = parsedLine
                } else {
                    return nil
                }
            } else {
                return nil
            }
        } else if let colonIdx = working.lastIndex(of: ":") {
            let suffix = String(working[working.index(after: colonIdx)...])
            guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber), let parsedLine = Int(suffix), parsedLine > 0 else {
                return nil
            }
            working = String(working[..<colonIdx])
            line = parsedLine
        }

        guard !working.isEmpty, !working.contains(":"), let decoded = working.removingPercentEncoding else {
            return nil
        }
        guard !decoded.isEmpty, !decoded.hasPrefix("/"), !decoded.contains("\\"), !decoded.contains(":") else {
            return nil
        }
        let segments = decoded.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { $0.isEmpty }) {
            return nil
        }
        return (path: decoded, line: line)
    }

    private static func isPathWithinRoot(_ candidate: String, root: String) -> Bool {
        if root == "/" { return candidate.hasPrefix("/") }
        return candidate == root || candidate.hasPrefix(root + "/")
    }

    private static func isPathWithinAnyRoot(_ candidate: String, roots: [String]) -> Bool {
        roots.contains { isPathWithinRoot(candidate, root: $0) }
    }

    private static func isRegularFile(at path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func regularFileSize(at path: String) -> UInt64? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0 else {
            return nil
        }
        return UInt64(st.st_size)
    }

    // MARK: - Row Readers & SQLite Statement Helpers

    private enum SQLBinding {
        case text(String)
        case int(Int64)
    }

    private func normalizeFilterValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "all"
        else {
            return nil
        }
        return trimmed
    }

    private func querySessionRow(id: String) throws -> SessionRowInput? {
        let startedByExpr = sessionColumns.contains("started_by") ? "started_by" : "NULL AS started_by"
        let sql = """
        SELECT id, title, project, project_path, started_at, ended_at, git_branch,
               version, message_count, jsonl_path, source, \(startedByExpr)
        FROM sessions WHERE id = ? LIMIT 1;
        """
        var found: SessionRowInput? = nil
        try withStatement(sql, bindings: [.text(id)]) { stmt in
            if try stepRow(stmt, sql: sql) {
                found = SessionRowInput(
                    id: columnText(stmt, 0) ?? id,
                    title: columnText(stmt, 1),
                    project: columnText(stmt, 2),
                    projectPath: columnText(stmt, 3),
                    startedAt: columnText(stmt, 4),
                    endedAt: columnText(stmt, 5),
                    gitBranch: columnText(stmt, 6),
                    version: columnText(stmt, 7),
                    messageCount: columnInt(stmt, 8) ?? 0,
                    jsonlPath: columnText(stmt, 9) ?? "",
                    source: columnText(stmt, 10) ?? "claude",
                    startedBy: columnText(stmt, 11)
                )
            }
        }
        return found
    }

    private func readSessionSummaryRow(_ stmt: OpaquePointer) -> SessionSummary {
        SessionSummary(
            id: columnText(stmt, 0) ?? "",
            rawTitle: columnText(stmt, 1),
            project: columnText(stmt, 2),
            projectPath: columnText(stmt, 3),
            startedAt: columnText(stmt, 4),
            endedAt: columnText(stmt, 5),
            gitBranch: columnText(stmt, 6),
            version: columnText(stmt, 7),
            messageCount: columnInt(stmt, 8) ?? 0,
            jsonlPath: columnText(stmt, 9),
            source: columnText(stmt, 10),
            startedBy: columnText(stmt, 11)
        )
    }

    private func readMessageRow(_ stmt: OpaquePointer) -> MessageRowInput {
        MessageRowInput(
            uuid: columnText(stmt, 0) ?? "",
            sessionId: columnText(stmt, 1),
            type: columnText(stmt, 2),
            parentUuid: columnText(stmt, 3),
            timestamp: columnText(stmt, 4),
            role: columnText(stmt, 5),
            text: columnText(stmt, 6),
            model: columnText(stmt, 7),
            isSidechain: columnInt(stmt, 8),
            agentId: columnText(stmt, 9),
            inputTokens: columnInt(stmt, 10),
            outputTokens: columnInt(stmt, 11),
            cwd: columnText(stmt, 12),
            skill: columnText(stmt, 13),
            turnDurationMs: columnInt(stmt, 14),
            contentType: columnText(stmt, 15),
            isMeta: columnInt(stmt, 16),
            visibility: columnText(stmt, 17),
            source: columnText(stmt, 18)
        )
    }

    private func readToolCallRow(_ stmt: OpaquePointer) -> ToolCallRowInput {
        ToolCallRowInput(
            id: columnText(stmt, 0) ?? "",
            messageUuid: columnText(stmt, 1) ?? "",
            sessionId: columnText(stmt, 2),
            name: columnText(stmt, 3) ?? "",
            presentation: columnText(stmt, 4),
            inputJson: columnText(stmt, 5),
            filePath: columnText(stmt, 6)
        )
    }

    private func readToolResultRow(_ stmt: OpaquePointer) -> ToolResultRowInput {
        ToolResultRowInput(
            toolUseId: columnText(stmt, 0) ?? "",
            messageUuid: columnText(stmt, 1) ?? "",
            sessionId: columnText(stmt, 2),
            content: columnText(stmt, 3),
            filePath: columnText(stmt, 4),
            isError: columnInt(stmt, 5)
        )
    }

    private func withStatement<T>(
        _ sql: String,
        bindings: [SQLBinding] = [],
        body: (OpaquePointer) throws -> T
    ) throws -> T {
        guard let handle = db else {
            throw ObeliskSQLiteError.openFailed(path: paths.dbPath, code: SQLITE_MISUSE, message: "Database is not open")
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "prepare error"
            if let stmt { sqlite3_finalize(stmt) }
            throw ObeliskSQLiteError.prepareFailed(sql: sql, code: rc, message: msg)
        }
        defer { sqlite3_finalize(prepared) }

        for (idx, binding) in bindings.enumerated() {
            let paramIndex = Int32(idx + 1)
            let bindRc: Int32
            switch binding {
            case let .text(str):
                bindRc = str.withCString { cStr in
                    sqlite3_bind_text(prepared, paramIndex, cStr, -1, sqliteTransientDestructor)
                }
            case let .int(val):
                bindRc = sqlite3_bind_int64(prepared, paramIndex, sqlite3_int64(val))
            }
            if bindRc != SQLITE_OK {
                let msg = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "bind error"
                throw ObeliskSQLiteError.prepareFailed(sql: sql, code: bindRc, message: msg)
            }
        }

        return try body(prepared)
    }

    private func stepRow(_ stmt: OpaquePointer, sql: String) throws -> Bool {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return true
        }
        if rc == SQLITE_DONE {
            return false
        }
        let msg = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "step error"
        throw ObeliskSQLiteError.stepFailed(sql: sql, code: rc, message: msg)
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func columnInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int64(sqlite3_column_int64(stmt, index))
    }

    private func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard let val = columnInt64(stmt, index) else { return nil }
        return Int(val)
    }

    private func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }
}
