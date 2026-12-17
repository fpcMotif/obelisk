// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite)
import CSQLite
#endif

enum SQLiteBindValue: Sendable {
    case null
    case int(Int)
    case int64(Int64)
    case double(Double)
    case text(String)
}

struct TestSQLiteError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// Test-only C `sqlite3` writer connection used exclusively by unit tests to seed
/// fixtures and simulate concurrent WAL / `writer.lock.sqlite` writers.
/// Production `ObeliskDatabase` NEVER uses this class and NEVER opens read-write.
final class TestSQLiteWriter {
    private var db: OpaquePointer?
    let path: String

    init(path: String) throws {
        self.path = path
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let handle {
                sqlite3_close(handle)
            }
            throw TestSQLiteError(message: "Failed to open writer DB at \(path): \(err)")
        }
        self.db = opened
        try exec("PRAGMA busy_timeout = 2000;")
    }

    deinit {
        close()
    }

    func close() {
        if let handle = db {
            sqlite3_close_v2(handle)
            db = nil
        }
    }

    func enableWAL() throws {
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
    }

    func checkpointTruncate() throws {
        try exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    func exec(_ sql: String) throws {
        guard let handle = db else {
            throw TestSQLiteError(message: "Writer connection closed")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let text = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errMsg {
                sqlite3_free(errMsg)
            }
            throw TestSQLiteError(message: "sqlite3_exec failed (\(rc)): \(text)")
        }
    }

    func run(_ sql: String, _ bindings: [SQLiteBindValue] = []) throws {
        guard let handle = db else {
            throw TestSQLiteError(message: "Writer connection closed")
        }
        var stmt: OpaquePointer?
        let prepRc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard prepRc == SQLITE_OK, let statement = stmt else {
            let text = String(cString: sqlite3_errmsg(handle))
            throw TestSQLiteError(message: "sqlite3_prepare_v2 failed (\(prepRc)): \(text) [SQL: \(sql)]")
        }
        defer { sqlite3_finalize(statement) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, value) in bindings.enumerated() {
            let paramIndex = Int32(idx + 1)
            let bindRc: Int32
            switch value {
            case .null:
                bindRc = sqlite3_bind_null(statement, paramIndex)
            case .int(let v):
                bindRc = sqlite3_bind_int64(statement, paramIndex, sqlite3_int64(v))
            case .int64(let v):
                bindRc = sqlite3_bind_int64(statement, paramIndex, sqlite3_int64(v))
            case .double(let v):
                bindRc = sqlite3_bind_double(statement, paramIndex, v)
            case .text(let s):
                bindRc = s.withCString { cStr in
                    sqlite3_bind_text(statement, paramIndex, cStr, -1, transient)
                }
            }
            guard bindRc == SQLITE_OK else {
                let text = String(cString: sqlite3_errmsg(handle))
                throw TestSQLiteError(message: "sqlite3_bind failed at \(paramIndex) (\(bindRc)): \(text)")
            }
        }

        let stepRc = sqlite3_step(statement)
        guard stepRc == SQLITE_DONE || stepRc == SQLITE_ROW else {
            let text = String(cString: sqlite3_errmsg(handle))
            throw TestSQLiteError(message: "sqlite3_step failed (\(stepRc)): \(text) [SQL: \(sql)]")
        }
    }

    func queryScalarInt(_ sql: String) throws -> Int {
        guard let handle = db else {
            throw TestSQLiteError(message: "Writer connection closed")
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            throw TestSQLiteError(message: "prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return 0
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func queryScalarString(_ sql: String) throws -> String? {
        guard let handle = db else {
            throw TestSQLiteError(message: "Writer connection closed")
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let statement = stmt else {
            throw TestSQLiteError(message: "prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        guard let ptr = sqlite3_column_text(statement, 0) else {
            return nil
        }
        return String(cString: ptr)
    }
}

struct SeededCorpus: Sendable {
    let rootDir: URL
    let homeDir: URL
    let dataDir: URL
    let dbPath: String
    let writerLockPath: String
    let projectAlphaDir: URL
    let projectBetaDir: URL
    let alphaMainSwiftFile: URL
    let alphaEditorTsFile: URL
    let alphaSubdir: URL
    let alphaEscapeSymlink: URL
    let outsideSecretFile: URL
    let outsideAppBundle: URL
    let activeMemoryMarkdownFile: URL
    let activeMemoryMarkdownBody: String
    let archivedMemoryMarkdownFile: URL
}

enum SeededDatabaseFixture {
    static let sensitiveMarker = "SECRET_TRANSCRIPT_PAYLOAD_DO_NOT_SYNC"

    /// Creates a unique realpath-resolved temporary directory so symlinked `/var` -> `/private/var`
    /// on macOS never skews `realpath` containment checks. Callers MUST clean up with `defer`.
    static func makeTempDirectory(prefix: String = "obelisk-loom-tests") throws -> URL {
        let baseTmp = FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: baseTmp, withIntermediateDirectories: true)
        let rawDir = baseTmp.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
        if let resolved = realpathString(rawDir.path) {
            return URL(fileURLWithPath: resolved, isDirectory: true)
        }
        return rawDir
    }

    static func realpathString(_ path: String) -> String? {
        guard let cPtr = realpath(path, nil) else {
            return nil
        }
        defer { free(cPtr) }
        return String(cString: cPtr)
    }

    /// Resolves the repository root from `#filePath` (`native/loom/Tests/ObeliskLoomCoreTests/...`).
    static func repositoryRootURL(filePath: StaticString = #filePath) -> URL {
        var url = URL(fileURLWithPath: "\(filePath)")
        // Pop: SeededDatabaseFixture.swift -> ObeliskLoomCoreTests -> Tests -> loom -> native -> <repoRoot>
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }
        return url
    }

    static func loadUpstreamSchemaSQL() throws -> String {
        let schemaURL = repositoryRootURL()
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("src")
            .appendingPathComponent("schema.sql")
        let sql = try String(contentsOf: schemaURL, encoding: .utf8)
        XCTAssertTrue(sql.contains("CREATE TABLE IF NOT EXISTS sessions"), "Upstream schema.sql missing sessions table")
        XCTAssertTrue(sql.contains("CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts"), "Upstream schema.sql missing messages_fts")
        XCTAssertTrue(sql.contains("CREATE TABLE IF NOT EXISTS memories"), "Upstream schema.sql missing memories table")
        return sql
    }

    /// Creates a WAL-mode Stage 1 `obelisk.sqlite` seeded with multi-provider sessions,
    /// quiet sessions, timestamp ties, ADR-0007 transcript structures, FTS5 tokens,
    /// subagents, workflows, summaries, and active/archived memories.
    @discardableResult
    static func createStandardCorpus(
        in rootDir: URL,
        includeSensitiveMarkers: Bool = false,
        keepWriterOpen: Bool = false
    ) throws -> (corpus: SeededCorpus, writer: TestSQLiteWriter?) {
        let fm = FileManager.default
        let homeDir = rootDir.appendingPathComponent("home", isDirectory: true)
        let dataDir = homeDir.appendingPathComponent(".obelisk", isDirectory: true)
        let projectAlphaDir = rootDir.appendingPathComponent("projects/alpha-app", isDirectory: true)
        let projectBetaDir = rootDir.appendingPathComponent("projects/beta-engine", isDirectory: true)

        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: projectAlphaDir.appendingPathComponent("src/subdir", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectAlphaDir.appendingPathComponent(".obelisk/memories", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectBetaDir.appendingPathComponent("pkg", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectBetaDir.appendingPathComponent(".obelisk/memories", isDirectory: true), withIntermediateDirectories: true)

        // Create real regular files, symlinks, and outside-root traps for allowlist tests.
        let alphaMainSwiftFile = projectAlphaDir.appendingPathComponent("src/main.swift")
        try """
        let mode = "ro"
        let cache = -16384
        """.write(to: alphaMainSwiftFile, atomically: true, encoding: .utf8)

        let alphaEditorTsFile = projectAlphaDir.appendingPathComponent("src/editor.ts")
        try "export const scheme = 'vscode';\n".write(to: alphaEditorTsFile, atomically: true, encoding: .utf8)

        let alphaReadme = projectAlphaDir.appendingPathComponent("README.md")
        try "# Alpha App\n".write(to: alphaReadme, atomically: true, encoding: .utf8)

        let betaWorkerFile = projectBetaDir.appendingPathComponent("pkg/worker.rs")
        try "pub fn run() {}\n".write(to: betaWorkerFile, atomically: true, encoding: .utf8)

        let outsideSecretFile = rootDir.appendingPathComponent("outside-secret.txt")
        try "TOP_SECRET_OUTSIDE_PROJECT_ROOT\n".write(to: outsideSecretFile, atomically: true, encoding: .utf8)

        let alphaEscapeSymlink = projectAlphaDir.appendingPathComponent("src/escape-link.txt")
        try fm.createSymbolicLink(at: alphaEscapeSymlink, withDestinationURL: outsideSecretFile)

        let outsideAppBundle = rootDir.appendingPathComponent("Evil.app", isDirectory: true)
        try fm.createDirectory(at: outsideAppBundle.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(
            to: outsideAppBundle.appendingPathComponent("Contents/MacOS/Evil"),
            atomically: true,
            encoding: .utf8
        )

        let activeMemoryMarkdownFile = projectAlphaDir.appendingPathComponent(".obelisk/memories/mem-alpha-active.md")
        let activeMemoryMarkdownBody = """
        # WAL Read-Only & Immutable Fallback

        Always open `obelisk.sqlite` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX`.
        See [main.swift](../../src/main.swift#L2) for the cache ceiling constant.
        """
        try activeMemoryMarkdownBody.write(to: activeMemoryMarkdownFile, atomically: true, encoding: .utf8)

        let archivedMemoryMarkdownFile = projectBetaDir.appendingPathComponent(".obelisk/memories/mem-beta-archived.md")
        try "# Deprecated Sync Notes\n\nArchived after Track 3 design finalized.\n".write(
            to: archivedMemoryMarkdownFile,
            atomically: true,
            encoding: .utf8
        )

        let dbPath = dataDir.appendingPathComponent("obelisk.sqlite").path
        let writerLockPath = dataDir.appendingPathComponent("writer.lock.sqlite").path

        let writer = try TestSQLiteWriter(path: dbPath)
        try writer.enableWAL()
        let schemaSQL = try loadUpstreamSchemaSQL()
        try writer.exec(schemaSQL)

        let markerSuffix = includeSensitiveMarkers ? " \(sensitiveMarker)" : ""

        try writer.exec("BEGIN IMMEDIATE;")

        // --- 1. Sessions (5 normal across providers + null source + tie-break + child agent + 2 quiet) ---
        let insertSessionSQL = """
        INSERT INTO sessions (
            id, title, project, project_path, started_at, ended_at, git_branch,
            version, message_count, jsonl_path, source, started_by
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """

        // 1a. Rich Claude session with literal `%` and `_` in title & branch
        try writer.run(insertSessionSQL, [
            .text("sess-claude-rich"),
            .text("Refactor WAL & FTS5 search 100%_safe" + markerSuffix),
            .text("alpha-app"),
            .text(projectAlphaDir.path),
            .text("2026-12-17T10:00:00.000Z"),
            .text("2026-12-17T10:30:00.000Z"),
            .text("feat/wal_100%"),
            .text("1.0.24"),
            .int(16),
            .text("/mock/claude/sess-claude-rich.jsonl"),
            .text("claude"),
            .null,
        ])

        // 1b. Codex session whose title would match `100%_safe` if SQL LIKE wildcards leaked!
        try writer.run(insertSessionSQL, [
            .text("sess-wildcard-trap"),
            .text("Refactor WAL & FTS5 search 1000Xsafe"),
            .text("alpha-app"),
            .text(projectAlphaDir.path),
            .text("2026-12-17T09:00:00.000Z"),
            .text("2026-12-17T09:45:00.000Z"),
            .text("feat/walX1000"),
            .text("0.9.0"),
            .int(2),
            .text("/mock/codex/sess-wildcard-trap.jsonl"),
            .text("codex"),
            .null,
        ])

        // 1c & 1d. Timestamp tie-breaking pair at COALESCE(ended_at, started_at) = '2026-12-17T08:00:00.000Z'
        try writer.run(insertSessionSQL, [
            .text("sess-tie-a"),
            .text("Kimi workflow session A"),
            .text("beta-engine"),
            .text(projectBetaDir.path),
            .text("2026-12-17T08:00:00.000Z"),
            .null, // COALESCE(ended_at, started_at) -> 08:00:00.000Z
            .text("main"),
            .text("2.1.0"),
            .int(2),
            .text("/mock/kimi/sess-tie-a.jsonl"),
            .text("kimi"),
            .null,
        ])

        try writer.run(insertSessionSQL, [
            .text("sess-tie-b"),
            .text("Pi branch compaction B"),
            .text("beta-engine"),
            .text(projectBetaDir.path),
            .text("2026-12-17T07:50:00.000Z"),
            .text("2026-12-17T08:00:00.000Z"), // Ties with sess-tie-a!
            .text("main"),
            .text("0.4.2"),
            .int(3),
            .text("/mock/pi/sess-tie-b.jsonl"),
            .text("pi"),
            .null,
        ])

        // 1e. Antigravity child-agent session (messages have agent_id == session_id)
        try writer.run(insertSessionSQL, [
            .text("sess-child-agent"),
            .text("Child agent first-class session"),
            .text("alpha-app"),
            .text(projectAlphaDir.path),
            .text("2026-12-17T07:00:00.000Z"),
            .text("2026-12-17T07:15:00.000Z"),
            .text("swarm/wave-2"),
            .text("3.0.0"),
            .int(2),
            .text("/mock/antigravity/sess-child-agent.jsonl"),
            .text("antigravity"),
            .text("agent"),
        ])

        // 1f. Legacy NULL-source session (COALESCE(source, 'claude') == 'claude')
        try writer.run(insertSessionSQL, [
            .text("sess-null-source"),
            .text("Legacy null-source Claude session"),
            .text("alpha-app"),
            .text(projectAlphaDir.path),
            .text("2026-12-17T06:00:00.000Z"),
            .text("2026-12-17T06:10:00.000Z"),
            .text("legacy"),
            .text("0.1.0"),
            .int(1),
            .text("/mock/claude/legacy.jsonl"),
            .null,
            .null,
        ])

        // 1g & 1h. Quiet / untitled sessions (NULL title and empty-string title, plus noise projects)
        try writer.run(insertSessionSQL, [
            .text("sess-quiet-null"),
            .null,
            .text("od-conn-test-1"),
            .text("/nonexistent/od-conn-test-1"),
            .text("2026-12-17T11:00:00.000Z"),
            .text("2026-12-17T11:01:00.000Z"),
            .null,
            .text("1.0.0"),
            .int(0),
            .text("/mock/claude/quiet-null.jsonl"),
            .text("claude"),
            .null,
        ])

        try writer.run(insertSessionSQL, [
            .text("sess-quiet-empty"),
            .text(""),
            .text("deadbeef0123"),
            .text("/nonexistent/deadbeef0123"),
            .text("2026-12-17T05:00:00.000Z"),
            .text("2026-12-17T05:01:00.000Z"),
            .null,
            .text("1.0.0"),
            .int(1),
            .text("/mock/codex/quiet-empty.jsonl"),
            .text("codex"),
            .null,
        ])

        // --- 2. Messages ---
        let insertMessageSQL = """
        INSERT INTO messages (
            uuid, session_id, type, parent_uuid, timestamp, role, text, content_type,
            is_meta, visibility, model, is_sidechain, agent_id, input_tokens, output_tokens,
            cwd, skill, turn_duration_ms, source, harness_kind
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """

        // 2a. System metadata message (visible in timeline as `meta`, excluded from FTS search)
        try writer.run(insertMessageSQL, [
            .text("m-01-meta"),
            .text("sess-claude-rich"),
            .text("user"),
            .null,
            .text("2026-12-17T10:00:01.000Z"),
            .text("user"),
            .text("<system-reminder>Context loaded with meta_only_token_xyz\(markerSuffix)</system-reminder>"),
            .text("text"),
            .int(1),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .text("context"),
        ])

        // 2b. User prompt with phrase, multi-word, and hyphenated `writer-lease` tokens
        try writer.run(insertMessageSQL, [
            .text("m-02-user"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-01-meta"),
            .text("2026-12-17T10:00:02.000Z"),
            .text("user"),
            .text("Please verify writer-lease concurrency and exact phrase alpha beta gamma in the SQLite core.\(markerSuffix)"),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2c. Hidden and Inactive messages (MUST be excluded from both timeline and FTS5!)
        try writer.run(insertMessageSQL, [
            .text("m-03-hidden"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .null,
            .text("2026-12-17T10:00:03.000Z"),
            .text("assistant"),
            .text("hidden_secret_token_999 transport envelope"),
            .text("text"),
            .int(0),
            .text("hidden"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .int(50),
            .int(10),
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-03-inactive"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .null,
            .text("2026-12-17T10:00:04.000Z"),
            .text("assistant"),
            .text("inactive_branch_token_888 superseded turn"),
            .text("text"),
            .int(0),
            .text("inactive"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .int(100),
            .int(25),
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2d. Assistant response + parent-linked thinking (`m-04-resp:think:1` & `:2` at same timestamp)
        //     + trailing tool_use messages across attached & orphaned empty-text tool_result carriers
        try writer.run(insertMessageSQL, [
            .text("m-04-resp"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-02-user"),
            .text("2026-12-17T10:01:00.000Z"),
            .text("assistant"),
            .text("Let me inspect and edit the files."),
            .text("text"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .int(1200),
            .int(350),
            .text(projectAlphaDir.path),
            .null,
            .int(4200),
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-04-resp:think:1"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-04-resp"),
            .text("2026-12-17T10:01:00.000Z"),
            .text("assistant"),
            .text("Parent-linked reasoning part 1."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-04-resp:think:2"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-04-resp"),
            .text("2026-12-17T10:01:00.000Z"),
            .text("assistant"),
            .text("Parent-linked reasoning part 2."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-04b-user"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-04-resp"),
            .text("2026-12-17T10:01:00.400Z"),
            .text("user"),
            .text("Go ahead and apply the edits."),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-04c-plan"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-04b-user"),
            .text("2026-12-17T10:01:00.800Z"),
            .text("assistant"),
            .text("Applying edits and running checks now."),
            .text("text"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .int(640),
            .int(180),
            .text(projectAlphaDir.path),
            .null,
            .int(2100),
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-05-tu1"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-04c-plan"),
            .text("2026-12-17T10:01:01.000Z"),
            .text("assistant"),
            .null,
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-06-tr-attached"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-05-tu1"),
            .text("2026-12-17T10:01:02.000Z"),
            .text("user"),
            .text("attached tool_result carrier text"),
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // Orphaned tool_result carrier with empty text (must be omitted by omitToolResultMessage!)
        try writer.run(insertMessageSQL, [
            .text("m-07-tr-orphan-empty"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-06-tr-attached"),
            .text("2026-12-17T10:01:03.000Z"),
            .text("user"),
            .text(""),
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-08-tu2"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-07-tr-orphan-empty"),
            .text("2026-12-17T10:01:04.000Z"),
            .text("assistant"),
            .null,
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-09-tr2"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-08-tu2"),
            .text("2026-12-17T10:01:05.000Z"),
            .text("user"),
            .null,
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-09b-user"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-09-tr2"),
            .text("2026-12-17T10:01:59.000Z"),
            .text("user"),
            .text("Now run the adapter-review skill and verification workflow."),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2e. Skill tool_use (`presentation = 'skill'`) + `skill_instructions` + `skillOnly` boundary
        try writer.run(insertMessageSQL, [
            .text("m-10-skill-tu"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-09b-user"),
            .text("2026-12-17T10:02:00.000Z"),
            .text("assistant"),
            .null,
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .text("adapter-review"),
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-11-skill-tr"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-10-skill-tu"),
            .text("2026-12-17T10:02:01.000Z"),
            .text("user"),
            .text(""),
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-12-skill-md"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-11-skill-tr"),
            .text("2026-12-17T10:02:02.000Z"),
            .text("user"),
            .text("# Adapter Review Skill\n\nVerify ADR-0007 conformance."),
            .text("skill_instructions"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // Consecutive non-skill tool_use run AFTER skillOnly (must NOT merge into m-10-skill-tu,
        // MUST merge m-13-tu-after-skill + m-14-tu-workflow together!)
        try writer.run(insertMessageSQL, [
            .text("m-13-tu-after-skill"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-12-skill-md"),
            .text("2026-12-17T10:02:03.000Z"),
            .text("assistant"),
            .null,
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-13b-tr"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-13-tu-after-skill"),
            .text("2026-12-17T10:02:04.000Z"),
            .text("user"),
            .null,
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-14-tu-workflow"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-13b-tr"),
            .text("2026-12-17T10:02:05.000Z"),
            .text("assistant"),
            .text("Running verification workflow"),
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-14b-tr"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-14-tu-workflow"),
            .text("2026-12-17T10:02:06.000Z"),
            .text("user"),
            .null,
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2f. Sequential thinking run merging onto following assistant message
        try writer.run(insertMessageSQL, [
            .text("m-15-think-a"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-14b-tr"),
            .text("2026-12-17T10:03:00.000Z"),
            .text("assistant"),
            .text("Sequential thought step A."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-16-think-b"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-15-think-a"),
            .text("2026-12-17T10:03:01.000Z"),
            .text("assistant"),
            .text("Sequential thought step B."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-17-final-assistant"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-16-think-b"),
            .text("2026-12-17T10:03:02.000Z"),
            .text("assistant"),
            .text("All WAL and FTS5 checks passed."),
            .text("text"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .int(800),
            .int(120),
            .text(projectAlphaDir.path),
            .null,
            .int(1500),
            .text("claude"),
            .null,
        ])

        // 2g. Trailing standalone sequential thinking run (no following assistant response)
        try writer.run(insertMessageSQL, [
            .text("m-18-standalone-think-1"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-17-final-assistant"),
            .text("2026-12-17T10:04:00.000Z"),
            .text("assistant"),
            .text("Trailing standalone thought 1."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-19-standalone-think-2"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-18-standalone-think-1"),
            .text("2026-12-17T10:04:01.000Z"),
            .text("assistant"),
            .text("Trailing standalone thought 2."),
            .text("thinking"),
            .int(0),
            .text("visible"),
            .text("claude-opus-4-6"),
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2h. Subagent `sub-1` messages inside `sess-claude-rich` (excluded from main timeline, searchable in FTS5)
        try writer.run(insertMessageSQL, [
            .text("m-sub1-user"),
            .text("sess-claude-rich"),
            .text("user"),
            .null,
            .text("2026-12-17T10:01:10.000Z"),
            .text("user"),
            .text("Verify query_only pragma and subagent_unique_search_token"),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(1),
            .text("sub-1"),
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-sub1-asst"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-sub1-user"),
            .text("2026-12-17T10:01:12.000Z"),
            .text("assistant"),
            .text("Verified PRAGMA query_only = ON."),
            .text("text"),
            .int(0),
            .text("visible"),
            .text("claude-haiku-4-5"),
            .int(1),
            .text("sub-1"),
            .int(300),
            .int(90),
            .text(projectAlphaDir.path),
            .null,
            .int(600),
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-sub1-tu"),
            .text("sess-claude-rich"),
            .text("assistant"),
            .text("m-sub1-asst"),
            .text("2026-12-17T10:01:13.000Z"),
            .text("assistant"),
            .null,
            .text("tool_use"),
            .int(0),
            .text("visible"),
            .text("claude-haiku-4-5"),
            .int(1),
            .text("sub-1"),
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-sub1-tr"),
            .text("sess-claude-rich"),
            .text("user"),
            .text("m-sub1-tu"),
            .text("2026-12-17T10:01:14.000Z"),
            .text("user"),
            .null,
            .text("tool_result"),
            .int(0),
            .text("visible"),
            .null,
            .int(1),
            .text("sub-1"),
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("claude"),
            .null,
        ])

        // 2i. Child-agent first-class session messages (`agent_id == session_id` MUST appear on main timeline!)
        try writer.run(insertMessageSQL, [
            .text("m-child-1"),
            .text("sess-child-agent"),
            .text("user"),
            .null,
            .text("2026-12-17T07:00:01.000Z"),
            .text("user"),
            .text("Assigned slice for child agent session"),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .text("sess-child-agent"), // agent_id == session_id!
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .text("antigravity"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-child-2"),
            .text("sess-child-agent"),
            .text("assistant"),
            .text("m-child-1"),
            .text("2026-12-17T07:00:05.000Z"),
            .text("assistant"),
            .text("Completed child agent slice cleanly."),
            .text("text"),
            .int(0),
            .text("visible"),
            .text("gemini-2.5-pro"),
            .int(0),
            .text("sess-child-agent"), // agent_id == session_id!
            .int(420),
            .int(110),
            .text(projectAlphaDir.path),
            .null,
            .int(900),
            .text("antigravity"),
            .null,
        ])

        // 2j. Messages in other providers/projects for FTS5 source & project filter tests
        try writer.run(insertMessageSQL, [
            .text("m-pi-1"),
            .text("sess-tie-b"),
            .text("user"),
            .null,
            .text("2026-12-17T07:55:00.000Z"),
            .text("user"),
            .text("Checking writer-lease behavior in beta-engine pi provider"),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectBetaDir.path),
            .null,
            .null,
            .text("pi"),
            .null,
        ])

        try writer.run(insertMessageSQL, [
            .text("m-legacy-null-source-1"),
            .text("sess-null-source"),
            .text("user"),
            .null,
            .text("2026-12-17T06:01:00.000Z"),
            .text("user"),
            .text("Legacy message with null source matching claude filter"),
            .text("text"),
            .int(0),
            .text("visible"),
            .null,
            .int(0),
            .null,
            .null,
            .null,
            .text(projectAlphaDir.path),
            .null,
            .null,
            .null,
            .null,
        ])

        // --- 3. Tool Calls (DELIBERATELY inserted in NON-ALPHABETICAL `name` order!) ---
        let insertToolCallSQL = """
        INSERT INTO tool_calls (
            id, message_uuid, session_id, name, presentation, input_json, file_path
        ) VALUES (?, ?, ?, ?, ?, ?, ?);
        """

        // On `m-05-tu1`: insert `Write`, then `Bash`, then `Edit` (alphabetical index order would be Bash, Edit, Write!)
        try writer.run(insertToolCallSQL, [
            .text("tc-write-1"),
            .text("m-05-tu1"),
            .text("sess-claude-rich"),
            .text("Write"),
            .text("default"),
            .text(#"{"file_path":"src/new.swift","content":"let x = 1\nlet y = 2\n"}"# + (includeSensitiveMarkers ? "" : "")),
            .text(projectAlphaDir.appendingPathComponent("src/new.swift").path),
        ])

        try writer.run(insertToolCallSQL, [
            .text("tc-bash-2"),
            .text("m-05-tu1"),
            .text("sess-claude-rich"),
            .text("Bash"),
            .text("default"),
            .text("{\"command\":\"swift test --parallel\",\"description\":\"Run test suite\(markerSuffix)\"}"),
            .null,
        ])

        try writer.run(insertToolCallSQL, [
            .text("tc-edit-3"),
            .text("m-05-tu1"),
            .text("sess-claude-rich"),
            .text("Edit"),
            .text("default"),
            .text(#"{"file_path":"src/main.swift","old_string":"let mode = \"rw\"\nlet cache = 0\n","new_string":"let mode = \"ro\"\nlet cache = -16384\n"}"#),
            .text(alphaMainSwiftFile.path),
        ])

        // On `m-08-tu2`: insert `Read`, then `Agent` (non-alphabetical: Read before Agent!)
        try writer.run(insertToolCallSQL, [
            .text("tc-read-4"),
            .text("m-08-tu2"),
            .text("sess-claude-rich"),
            .text("Read"),
            .text("default"),
            .text(#"{"file_path":"src/main.swift"}"#),
            .text(alphaMainSwiftFile.path),
        ])

        try writer.run(insertToolCallSQL, [
            .text("tc-agent-5"),
            .text("m-08-tu2"),
            .text("sess-claude-rich"),
            .text("Agent"),
            .text("default"),
            .text(#"{"subagent_type":"verifier","description":"Audit WAL pragmas","prompt":"Verify query_only pragma"}"#),
            .null,
        ])

        // On `m-10-skill-tu`: `Skill` with `presentation = 'skill'`
        try writer.run(insertToolCallSQL, [
            .text("tc-skill-6"),
            .text("m-10-skill-tu"),
            .text("sess-claude-rich"),
            .text("Skill"),
            .text("skill"),
            .text(#"{"skill":"adapter-review","args":"--strict"}"#),
            .null,
        ])

        // On `m-13-tu-after-skill` and `m-14-tu-workflow`: `Read` then `Workflow`
        try writer.run(insertToolCallSQL, [
            .text("tc-read-7"),
            .text("m-13-tu-after-skill"),
            .text("sess-claude-rich"),
            .text("Read"),
            .text("default"),
            .text(#"{"file_path":"README.md"}"#),
            .text(alphaReadme.path),
        ])

        try writer.run(insertToolCallSQL, [
            .text("tc-workflow-8"),
            .text("m-14-tu-workflow"),
            .text("sess-claude-rich"),
            .text("Workflow"),
            .text("default"),
            .text(#"{"workflow":"verify-all"}"#),
            .null,
        ])

        // On subagent `m-sub1-tu`: insert `Write` then `Bash` (non-alphabetical to verify subagent ORDER BY tc.rowid!)
        try writer.run(insertToolCallSQL, [
            .text("tc-sub1-write"),
            .text("m-sub1-tu"),
            .text("sess-claude-rich"),
            .text("Write"),
            .text("default"),
            .text(#"{"file_path":"src/probe.txt","content":"ok"}"#),
            .null,
        ])

        try writer.run(insertToolCallSQL, [
            .text("tc-sub1-bash"),
            .text("m-sub1-tu"),
            .text("sess-claude-rich"),
            .text("Bash"),
            .text("default"),
            .text(#"{"command":"sqlite3 :memory: 'PRAGMA query_only;'"}"#),
            .null,
        ])

        // --- 4. Tool Results (including `is_error = 1` on `tc-bash-2`) ---
        let insertToolResultSQL = """
        INSERT INTO tool_results (
            tool_use_id, message_uuid, session_id, content, file_path, is_error
        ) VALUES (?, ?, ?, ?, ?, ?);
        """

        try writer.run(insertToolResultSQL, [
            .text("tc-write-1"),
            .text("m-06-tr-attached"),
            .text("sess-claude-rich"),
            .text("File created successfully at src/new.swift"),
            .text(projectAlphaDir.appendingPathComponent("src/new.swift").path),
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-bash-2"),
            .text("m-06-tr-attached"),
            .text("sess-claude-rich"),
            .text("Exit code 1: compile error before edit\(markerSuffix)"),
            .null,
            .int(1), // Error result!
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-edit-3"),
            .text("m-06-tr-attached"),
            .text("sess-claude-rich"),
            .text("Updated src/main.swift"),
            .text(alphaMainSwiftFile.path),
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-read-4"),
            .text("m-09-tr2"),
            .text("sess-claude-rich"),
            .text("     1\tlet mode = \"ro\"\n     2\tlet cache = -16384"),
            .text(alphaMainSwiftFile.path),
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-agent-5"),
            .text("m-09-tr2"),
            .text("sess-claude-rich"),
            .text("Audit complete: PRAGMA query_only = ON verified."),
            .null,
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-skill-6"),
            .text("m-11-skill-tr"),
            .text("sess-claude-rich"),
            .text("Launching skill: adapter-review"),
            .null,
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-read-7"),
            .text("m-13b-tr"),
            .text("sess-claude-rich"),
            .text("# Alpha App"),
            .text(alphaReadme.path),
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-workflow-8"),
            .text("m-14b-tr"),
            .text("sess-claude-rich"),
            .text("Workflow verify-all completed (3 agents)"),
            .null,
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-sub1-write"),
            .text("m-sub1-tr"),
            .text("sess-claude-rich"),
            .text("Wrote probe.txt"),
            .null,
            .int(0),
        ])

        try writer.run(insertToolResultSQL, [
            .text("tc-sub1-bash"),
            .text("m-sub1-tr"),
            .text("sess-claude-rich"),
            .text("1"),
            .null,
            .int(0),
        ])

        // --- 5. Subagents ---
        try writer.run("""
        INSERT INTO subagents (
            agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?);
        """, [
            .text("sub-1"),
            .text("sess-claude-rich"),
            .text("tc-agent-5"),
            .text("verifier"),
            .text("Audit WAL pragmas" + markerSuffix),
            .int(650),
            .int(390),
        ])

        // --- 6. Workflows & Workflow Agents ---
        try writer.run("""
        INSERT INTO workflows (
            run_id, session_id, parent_tool_use_id, task_id, script, result_json, timestamp,
            agent_count, duration_ms, total_tokens, status, workflow_name
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """, [
            .text("wf-run-1"),
            .text("sess-claude-rich"),
            .text("tc-workflow-8"),
            .text("task-verify"),
            .text("run_verify()" + markerSuffix),
            .text(#"{"ok":true}"#),
            .text("2026-12-17T10:02:05.000Z"),
            .int(3),
            .int(2400),
            .int(1850),
            .text("completed"),
            .text("verify-all"),
        ])

        let insertWorkflowAgentSQL = """
        INSERT INTO workflow_agents (
            agent_id, run_id, session_id, agent_type, description, phase, label,
            model, state, duration_ms, tokens, tool_calls
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """

        try writer.run(insertWorkflowAgentSQL, [
            .text("sub-1"),
            .text("wf-run-1"),
            .text("sess-claude-rich"),
            .text("verifier"),
            .text("Pragma auditor"),
            .text("Gather"),
            .text("audit-pragmas"),
            .text("claude-haiku-4-5"),
            .text("completed"),
            .int(650),
            .int(390),
            .int(2),
        ])

        try writer.run(insertWorkflowAgentSQL, [
            .text("wf-agent-2"),
            .text("wf-run-1"),
            .text("sess-claude-rich"),
            .text("reviewer"),
            .text("FTS5 verifier"),
            .text("Verify"),
            .text("check-fts5"),
            .text("claude-sonnet-4-6"),
            .text("completed"),
            .int(950),
            .int(860),
            .int(4),
        ])

        try writer.run(insertWorkflowAgentSQL, [
            .text("wf-agent-3"),
            .text("wf-run-1"),
            .text("sess-claude-rich"),
            .text("reporter"),
            .text("Unphased summary reporter"),
            .null, // Tests phase fallback to "Other"!
            .text("report"),
            .text("claude-haiku-4-5"),
            .text("completed"),
            .int(800),
            .int(600),
            .int(1),
        ])

        // --- 7. Summaries (`visible` + `inactive`) ---
        let insertSummarySQL = """
        INSERT INTO summaries (
            id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """

        try writer.run(insertSummarySQL, [
            .text("sum-visible-1"),
            .text("sess-claude-rich"),
            .text("2026-12-17T10:29:00.000Z"),
            .text("claude"),
            .text("Refactored WAL reader and verified FTS5 search." + markerSuffix),
            .text("visible"),
            .int(500),
            .int(80),
        ])

        try writer.run(insertSummarySQL, [
            .text("sum-inactive-2"),
            .text("sess-claude-rich"),
            .text("2026-12-17T10:15:00.000Z"),
            .text("claude"),
            .text("Superseded pre-compaction summary."),
            .text("inactive"),
            .int(400),
            .int(60),
        ])

        // --- 8. Index State ( NEVER `__app_heartbeat__` unless testing negative privacy! ) ---
        try writer.run("""
        INSERT INTO index_state (jsonl_path, mtime, lines_processed, replay_required, cursor)
        VALUES (?, ?, ?, ?, ?);
        """, [
            .text("/mock/claude/sess-claude-rich.jsonl"),
            .double(1_765_965_600.0),
            .int(42),
            .int(0),
            .text("{\"offset\":4096}" + markerSuffix),
        ])

        // --- 9. Memories (Active on disk, Archived tombstone, Active with missing disk file) ---
        // NOTE: Never put `sensitiveMarker` in `memories` so the Track 3 negative privacy test can
        // prove zero bytes from non-memory tables ever leak into `MemorySyncSeam`!
        let insertMemorySQL = """
        INSERT INTO memories (
            id, session_id, project, message_start, message_end, path, anchors,
            summary, created_at, deleted_at, deleted_reason
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """

        try writer.run(insertMemorySQL, [
            .text("mem-alpha-active"),
            .text("sess-claude-rich"),
            .text("alpha-app"),
            .text("m-02-user"),
            .text("m-17-final-assistant"),
            .text(activeMemoryMarkdownFile.path),
            .text(#"[{"label":"main.swift","path":"src/main.swift"}]"#),
            .text("WAL read-only pragma rules and immutable fallback"),
            .text("2026-12-17T10:31:00.000Z"),
            .null,
            .null,
        ])

        try writer.run(insertMemorySQL, [
            .text("mem-beta-archived"),
            .text("sess-tie-b"),
            .text("beta-engine"),
            .null,
            .null,
            .text(archivedMemoryMarkdownFile.path),
            .null,
            .text("Deprecated sync prototype notes"),
            .text("2026-12-16T09:00:00.000Z"),
            .text("2026-12-17T11:30:00.000Z"),
            .text("Superseded by Track 3 design"),
        ])

        try writer.run(insertMemorySQL, [
            .text("mem-missing-disk-file"),
            .text("sess-claude-rich"),
            .text("alpha-app"),
            .null,
            .null,
            .text(projectAlphaDir.appendingPathComponent(".obelisk/memories/deleted-on-disk.md").path),
            .text("malformed-json-anchors"),
            .text("Memory whose markdown file was moved or deleted"),
            .text("2026-12-15T08:00:00.000Z"),
            .null,
            .null,
        ])

        try writer.exec("COMMIT;")

        let corpus = SeededCorpus(
            rootDir: rootDir,
            homeDir: homeDir,
            dataDir: dataDir,
            dbPath: dbPath,
            writerLockPath: writerLockPath,
            projectAlphaDir: projectAlphaDir,
            projectBetaDir: projectBetaDir,
            alphaMainSwiftFile: alphaMainSwiftFile,
            alphaEditorTsFile: alphaEditorTsFile,
            alphaSubdir: projectAlphaDir.appendingPathComponent("src/subdir", isDirectory: true),
            alphaEscapeSymlink: alphaEscapeSymlink,
            outsideSecretFile: outsideSecretFile,
            outsideAppBundle: outsideAppBundle,
            activeMemoryMarkdownFile: activeMemoryMarkdownFile,
            activeMemoryMarkdownBody: activeMemoryMarkdownBody,
            archivedMemoryMarkdownFile: archivedMemoryMarkdownFile
        )

        if keepWriterOpen {
            return (corpus, writer)
        } else {
            writer.close()
            return (corpus, nil)
        }
    }

    /// Builds a Stage 3 migrated SQLite database with inline `body`, `updated_at`,
    /// `content_hash`, and `sync_version` columns on `memories`, and NO local markdown file on disk.
    static func createStage3MigratedDatabase(in rootDir: URL) throws -> String {
        let dbPath = rootDir.appendingPathComponent("stage3-data/obelisk.sqlite").path
        let writer = try TestSQLiteWriter(path: dbPath)
        defer { writer.close() }

        try writer.enableWAL()
        try writer.exec(try loadUpstreamSchemaSQL())
        try writer.exec("""
        ALTER TABLE memories ADD COLUMN body TEXT;
        ALTER TABLE memories ADD COLUMN updated_at TEXT;
        ALTER TABLE memories ADD COLUMN content_hash TEXT;
        ALTER TABLE memories ADD COLUMN sync_version INTEGER;
        """)

        try writer.run("""
        INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """, [
            .text("sess-stage3"),
            .text("Cross-Mac Synced Session"),
            .text("sync-proj"),
            .text("/Users/remote-mac/sync-proj"),
            .text("2026-12-17T11:00:00.000Z"),
            .text("2026-12-17T11:10:00.000Z"),
            .text("claude"),
        ])

        try writer.run("""
        INSERT INTO memories (
            id, session_id, project, message_start, message_end, path, anchors,
            summary, created_at, deleted_at, deleted_reason,
            body, updated_at, content_hash, sync_version
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """, [
            .text("mem-stage3-remote"),
            .text("sess-stage3"),
            .text("sync-proj"),
            .text("m-1"),
            .text("m-5"),
            .text("/Users/other-machine-does-not-exist/.obelisk/memories/remote-only.md"),
            .text(#"[{"label":"MemorySyncSeam","path":"Sources/ObeliskLoomCore/MemorySyncSeam.swift"}]"#),
            .text("Synced inline memory without local markdown file"),
            .text("2026-12-17T11:00:00.000Z"),
            .null,
            .null,
            .text("# Synced Inline Memory\n\nBody stored directly in SQLite `memories.body`."),
            .text("2026-12-17T12:15:00.000Z"),
            .text("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            .int64(42),
        ])

        return dbPath
    }
}
