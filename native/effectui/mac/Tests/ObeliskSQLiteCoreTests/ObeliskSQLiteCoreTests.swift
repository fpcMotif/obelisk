// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
@testable import ObeliskSQLiteCore
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite3
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class ObeliskSQLiteCoreTests: XCTestCase {
    private var createdTempDirs: [String] = []

    override func tearDown() {
        for dir in createdTempDirs {
            _ = chmod(dir, 0o755)
            try? FileManager.default.removeItem(atPath: dir)
        }
        createdTempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDirectory(prefix: String = "obelisk-sqlite-core-test-") throws -> String {
        let baseTmp = ObeliskPaths.posixRealpath("/tmp") ?? "/tmp"
        let rawPath = ObeliskPaths.joinPosixPath(baseTmp, "\(prefix)\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: rawPath, withIntermediateDirectories: true)
        let real = ObeliskPaths.posixRealpath(rawPath) ?? rawPath
        createdTempDirs.append(real)
        return real
    }

    private func loadRepositorySchemaSQL() throws -> String {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            url.deleteLastPathComponent()
        }
        let schemaURL = url
            .appendingPathComponent("packages")
            .appendingPathComponent("core")
            .appendingPathComponent("src")
            .appendingPathComponent("schema.sql")
        return try String(contentsOf: schemaURL, encoding: .utf8)
    }

    private func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let text = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            XCTFail("sqlite3_exec failed: \(text)\nSQL:\n\(sql)")
            throw NSError(domain: "ObeliskSQLiteCoreTests", code: Int(rc), userInfo: [
                NSLocalizedDescriptionKey: text,
            ])
        }
    }

    private func createSeededWALDatabase(
        at dbPath: String,
        syncMemoryColumns: Bool = false,
        seedBlock: (OpaquePointer) throws -> Void
    ) throws {
        let dir = (dbPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        var rawDb: OpaquePointer?
        let rc = sqlite3_open_v2(
            dbPath,
            &rawDb,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX,
            nil
        )
        XCTAssertEqual(rc, SQLITE_OK)
        guard let db = rawDb else {
            XCTFail("Expected non-nil writable sqlite3 pointer")
            return
        }
        defer { sqlite3_close_v2(db) }

        try execSQL(db, "PRAGMA journal_mode = WAL;")
        let schemaSQL = try loadRepositorySchemaSQL()
        try execSQL(db, schemaSQL)

        if syncMemoryColumns {
            try execSQL(db, "ALTER TABLE memories ADD COLUMN body TEXT;")
            try execSQL(db, "ALTER TABLE memories ADD COLUMN updated_at TEXT;")
        }

        try seedBlock(db)
    }

    // MARK: - 1. Storage Path Precedence & Settings Reader

    func testStoragePathPrecedenceMatchesCoreContract() throws {
        // 1) OBELISK_HOME wins over ~/.obelisk and OBELISK_USE_XDG=1, and expands leading tilde.
        let custom = try ObeliskPaths.resolve(
            env: [
                "OBELISK_HOME": "~/portable/obelisk",
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { $0 == "/home/probe/.obelisk" }
        )
        XCTAssertEqual(custom.layout, .custom)
        XCTAssertEqual(custom.configDir, "/home/probe/portable/obelisk")
        XCTAssertEqual(custom.dataDir, "/home/probe/portable/obelisk")
        XCTAssertEqual(custom.dbPath, "/home/probe/portable/obelisk/obelisk.sqlite")
        XCTAssertEqual(custom.settingsPath, "/home/probe/portable/obelisk/settings.json")
        XCTAssertEqual(custom.writerLockPath, "/home/probe/portable/obelisk/writer.lock.sqlite")
        XCTAssertEqual(custom.recapDir, "/home/probe/portable/obelisk/recap")

        // Preserves trailing spaces in actual directory names.
        let trailingSpace = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": "/portable/obelisk "],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(trailingSpace.dataDir, "/portable/obelisk ")

        // Relative OBELISK_HOME must throw.
        XCTAssertThrowsError(
            try ObeliskPaths.resolve(
                env: ["OBELISK_HOME": "relative/obelisk"],
                homeDir: "/home/probe",
                pathExists: { _ in false }
            )
        ) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("OBELISK_HOME must be an absolute path or begin with ~"),
                "Unexpected error: \(error.localizedDescription)"
            )
        }

        // 2) Existing ~/.obelisk wins over OBELISK_USE_XDG=1.
        let legacyWins = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { $0 == "/home/probe/.obelisk" }
        )
        XCTAssertEqual(legacyWins.layout, .legacy)
        XCTAssertEqual(legacyWins.configDir, "/home/probe/.obelisk")
        XCTAssertEqual(legacyWins.dataDir, "/home/probe/.obelisk")

        // 3) OBELISK_USE_XDG=1 splits config and data when ~/.obelisk is absent.
        let xdg = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(xdg.layout, .xdg)
        XCTAssertEqual(xdg.configDir, "/xdg/config/obelisk")
        XCTAssertEqual(xdg.dataDir, "/xdg/data/obelisk")
        XCTAssertEqual(xdg.settingsPath, "/xdg/config/obelisk/settings.json")
        XCTAssertEqual(xdg.dbPath, "/xdg/data/obelisk/obelisk.sqlite")

        // Relative or tilde XDG vars do not throw and fall back to ~/.config & ~/.local/share.
        let xdgFallback = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "~/not-expanded",
                "XDG_DATA_HOME": "relative/data",
            ],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(xdgFallback.configDir, "/home/probe/.config/obelisk")
        XCTAssertEqual(xdgFallback.dataDir, "/home/probe/.local/share/obelisk")

        // 4) Non-'1' OBELISK_USE_XDG keeps legacy default.
        let defaultLegacy = try ObeliskPaths.resolve(
            env: ["OBELISK_USE_XDG": "true"],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(defaultLegacy.layout, .legacy)
        XCTAssertEqual(defaultLegacy.dataDir, "/home/probe/.obelisk")
    }

    func testSettingsReaderDistinguishesMissingFromCorruptJson() throws {
        let dir = try makeTempDirectory(prefix: "obelisk-settings-")
        let settingsPath = ObeliskPaths.joinPosixPath(dir, "settings.json")

        // ENOENT -> clean default (`vscode`, nil error).
        let missing = ObeliskPaths.readSettings(settingsPath: settingsPath)
        XCTAssertEqual(missing.editorScheme, .vscode)
        XCTAssertNil(missing.error)

        // Valid settings with cursor scheme.
        try Data("{\"editorScheme\":\"cursor\",\"autoRefresh\":true}".utf8)
            .write(to: URL(fileURLWithPath: settingsPath))
        let valid = ObeliskPaths.readSettings(settingsPath: settingsPath)
        XCTAssertEqual(valid.editorScheme, .cursor)
        XCTAssertNil(valid.error)

        // Corrupt JSON surfaces settings_error.
        try Data("{corrupt json".utf8).write(to: URL(fileURLWithPath: settingsPath))
        let corrupt = ObeliskPaths.readSettings(settingsPath: settingsPath)
        XCTAssertEqual(corrupt.editorScheme, .vscode)
        XCTAssertNotNil(corrupt.error)

        // Non-object JSON array surfaces settings_error.
        try Data("[1,2,3]".utf8).write(to: URL(fileURLWithPath: settingsPath))
        let arrayRoot = ObeliskPaths.readSettings(settingsPath: settingsPath)
        XCTAssertNotNil(arrayRoot.error)
        XCTAssertTrue(arrayRoot.error?.contains("not an object") == true)
    }

    // MARK: - 2. Missing DB & Read-Only WAL Pragmas

    func testMissingDatabaseDoesNotCreateEmptyFileAndReadOnlyPragmasAreEnforced() async throws {
        let home = try makeTempDirectory(prefix: "obelisk-missing-db-")
        let obeliskDir = ObeliskPaths.joinPosixPath(home, "custom-home")
        let actor = try ObeliskSQLiteActor(
            env: ["OBELISK_HOME": obeliskDir],
            homeDir: home
        )

        let bootstrapMissing = try await actor.getBootstrap()
        XCTAssertFalse(bootstrapMissing.db_exists)
        XCTAssertEqual(bootstrapMissing.layout, .custom)
        XCTAssertFalse(
            ObeliskPaths.posixPathExists(bootstrapMissing.db_path),
            "Read-only actor must NEVER create an empty SQLite file when dbPath is missing"
        )

        let emptyCat = try await actor.queryCatalogue(CatalogueInput())
        XCTAssertTrue(emptyCat.sessions.isEmpty)
        XCTAssertEqual(emptyCat.total_count, 0)

        // Now create a real WAL DB on disk; actor must detect it without creating writer.lock.sqlite or heartbeat.
        try createSeededWALDatabase(at: bootstrapMissing.db_path) { db in
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, started_at, ended_at, message_count, source)
                VALUES ('s1', 'WAL Pragma Check', 'obelisk', '2026-12-17T01:00:00Z', '2026-12-17T01:05:00Z', 2, 'claude');
                """
            )
        }

        let bootstrapLive = try await actor.getBootstrap()
        XCTAssertTrue(bootstrapLive.db_exists)
        XCTAssertGreaterThan(bootstrapLive.db_size_bytes, 0)
        XCTAssertEqual(bootstrapLive.sqlite_pragmas.journal_mode.lowercased(), "wal")
        XCTAssertEqual(bootstrapLive.sqlite_pragmas.busy_timeout, 250)
        XCTAssertEqual(bootstrapLive.sqlite_pragmas.query_only, 1)
        XCTAssertEqual(bootstrapLive.sqlite_pragmas.cache_size, -4096)
        XCTAssertGreaterThanOrEqual(bootstrapLive.sqlite_pragmas.mmap_size, 0)
        XCTAssertFalse(
            ObeliskPaths.posixPathExists(bootstrapLive.writer_lock_path),
            "Read-only viewer must never touch writer.lock.sqlite"
        )

        await actor.releaseMemory()
        let catAfterRelease = try await actor.queryCatalogue(CatalogueInput())
        XCTAssertEqual(catAfterRelease.sessions.map(\.id), ["s1"])
    }

    // MARK: - 3. Catalogue Ordering, Filters, Unicode UDF & FTS5 Fallback

    func testCatalogueOrderingFiltersUnicodeUdfAndFts5Fallback() async throws {
        let dir = try makeTempDirectory(prefix: "obelisk-catalogue-")
        let dbPath = ObeliskPaths.joinPosixPath(dir, "obelisk.sqlite")

        try createSeededWALDatabase(at: dbPath) { db in
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, message_count, source)
                VALUES
                  ('s-alpha', 'École Architecture Review', 'obelisk', '/repo/obelisk', '2026-12-15T10:00:00Z', '2026-12-15T11:00:00Z', 'feat/école', 4, 'claude'),
                  ('s-tie-a', 'Tie Breaker A', 'obelisk', '/repo/obelisk', '2026-12-16T12:00:00Z', '2026-12-16T12:30:00Z', 'main', 3, 'codex'),
                  ('s-tie-b', 'Tie Breaker B', 'effect-ui', '/repo/effect-ui', '2026-12-16T12:30:00Z', NULL, 'ÜBER-branch', 5, 'codex'),
                  ('s-quiet-1', '', 'obelisk', '/repo/obelisk', '2026-12-17T01:00:00Z', '2026-12-17T01:01:00Z', 'main', 1, 'claude'),
                  ('s-quiet-2', NULL, 'obelisk', '/repo/obelisk', '2026-12-14T01:00:00Z', NULL, 'main', 1, 'kimi');

                INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, source)
                VALUES
                  ('m1', 's-alpha', 'user', '2026-12-15T10:01:00Z', 'user', 'Investigate virtualized FTS5 SQLite mmap throughput', 'text', 0, 'visible', 'claude'),
                  ('m2', 's-tie-a', 'assistant', '2026-12-16T12:02:00Z', 'assistant', 'Resolved foo-bar and baz token edge case cleanly', 'text', 0, 'visible', 'codex'),
                  ('m3-meta', 's-tie-b', 'user', '2026-12-16T12:31:00Z', 'user', 'HiddenMetaSecretToken that is_meta=1 must exclude', 'text', 1, 'visible', 'codex'),
                  ('m4-hidden', 's-tie-b', 'assistant', '2026-12-16T12:32:00Z', 'assistant', 'HiddenVisibilitySecretToken that inactive must exclude', 'text', 0, 'inactive', 'codex');
                """
            )
        }

        let actor = try ObeliskSQLiteActor(env: ["OBELISK_HOME": dir], homeDir: dir)

        // Ordering: `COALESCE(ended_at, started_at) DESC, id DESC`, excluding quiet sessions by default.
        // s-tie-b (COALESCE = 12:30, id 's-tie-b') > s-tie-a (COALESCE = 12:30, id 's-tie-a') > s-alpha (11:00).
        let defaultCat = try await actor.queryCatalogue(CatalogueInput(limit: 60, offset: 0))
        XCTAssertEqual(defaultCat.sessions.map(\.id), ["s-tie-b", "s-tie-a", "s-alpha"])
        XCTAssertEqual(defaultCat.total_count, 3)
        XCTAssertEqual(defaultCat.quiet_count, 2)
        XCTAssertFalse(defaultCat.has_more)

        // Pagination check (`limit: 2`).
        let page1 = try await actor.queryCatalogue(CatalogueInput(limit: 2, offset: 0))
        XCTAssertEqual(page1.sessions.map(\.id), ["s-tie-b", "s-tie-a"])
        XCTAssertTrue(page1.has_more)

        // Quiet toggle returns untitled/empty-title sessions in COALESCE DESC order.
        let quietCat = try await actor.queryCatalogue(CatalogueInput(quiet: true))
        XCTAssertEqual(quietCat.sessions.map(\.id), ["s-quiet-1", "s-quiet-2"])
        XCTAssertEqual(quietCat.total_count, 2)

        // Source & project filters + Facets.
        let codexOnly = try await actor.queryCatalogue(CatalogueInput(source: "codex"))
        XCTAssertEqual(codexOnly.sessions.map(\.id), ["s-tie-b", "s-tie-a"])

        let projectOnly = try await actor.queryCatalogue(CatalogueInput(project: "effect-ui"))
        XCTAssertEqual(projectOnly.sessions.map(\.id), ["s-tie-b"])

        let facets = try await actor.queryFacets(FacetsInput(source: "all"))
        XCTAssertEqual(facets.sources, ["claude", "codex", "kimi"])
        XCTAssertEqual(facets.total_sessions, 5)
        XCTAssertEqual(facets.quiet_sessions, 2)
        XCTAssertEqual(facets.projects.map(\.project), ["obelisk", "effect-ui"])

        // Unicode non-ASCII case-insensitive `catalogue_contains` (`École` <-> `école`, `ÜBER` <-> `über`).
        let ecoleHits = try await actor.queryCatalogue(CatalogueInput(query: "école"))
        XCTAssertEqual(ecoleHits.sessions.map(\.id), ["s-alpha"])

        let uberHits = try await actor.queryCatalogue(CatalogueInput(query: "über"))
        XCTAssertEqual(uberHits.sessions.map(\.id), ["s-tie-b"])

        // FTS5 `messages_fts` match + snippet extraction.
        let ftsHits = try await actor.queryCatalogue(CatalogueInput(query: "virtualized throughput"))
        XCTAssertEqual(ftsHits.sessions.map(\.id), ["s-alpha"])
        XCTAssertNotNil(ftsHits.sessions.first?.fts_snippet)
        XCTAssertTrue(ftsHits.sessions.first?.fts_snippet?.contains("throughput") == true)

        // `is_meta = 1` and `visibility != 'visible'` MUST NOT appear in `messages_fts` hits.
        let metaHits = try await actor.queryCatalogue(CatalogueInput(query: "HiddenMetaSecretToken"))
        XCTAssertTrue(metaHits.sessions.isEmpty)
        let inactiveHits = try await actor.queryCatalogue(CatalogueInput(query: "HiddenVisibilitySecretToken"))
        XCTAssertTrue(inactiveHits.sessions.isEmpty)

        // Malformed FTS5 syntax (`foo-bar:baz*`) must fall back to `buildSafeFtsQuery` without throwing!
        let malformedHits = try await actor.queryCatalogue(CatalogueInput(query: "foo-bar:baz*"))
        XCTAssertEqual(malformedHits.sessions.map(\.id), ["s-tie-a"])
        XCTAssertNotNil(malformedHits.sessions.first?.fts_snippet)
    }

    // MARK: - 4. Session Rows (`tc.rowid` Order, Child-as-Session vs Subagent)

    func testSessionRowsPreservesToolCallRowidOrderAndTimelineScoping() async throws {
        let dir = try makeTempDirectory(prefix: "obelisk-session-rows-")
        let dbPath = ObeliskPaths.joinPosixPath(dir, "obelisk.sqlite")

        try createSeededWALDatabase(at: dbPath) { db in
            // Deliberately insert tool names in reverse alphabetical order (`ZetaTool`, `MiddleTool`, `AlphaTool`)
            // so if SQLite mistakenly scanned `idx_tc_session_name(session_id, name)` instead of `ORDER BY tc.rowid`,
            // the returned order would be scrambled to `AlphaTool, MiddleTool, ZetaTool`!
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, project_path, started_at, message_count, source)
                VALUES ('sess-1', 'Tool Order Test', 'obelisk', '/repo/obelisk', '2026-12-17T02:00:00Z', 4, 'claude');

                INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, visibility, agent_id)
                VALUES
                  ('u-1', 'sess-1', 'user', '2026-12-17T02:00:01Z', 'user', 'Run tools in order', 'text', 'visible', NULL),
                  ('a-1', 'sess-1', 'assistant', '2026-12-17T02:00:02Z', 'assistant', NULL, 'tool_use', 'visible', 'sess-1'),
                  ('a-hidden', 'sess-1', 'assistant', '2026-12-17T02:00:03Z', 'assistant', 'Hidden row', 'text', 'hidden', NULL),
                  ('sub-m1', 'sess-1', 'assistant', '2026-12-17T02:00:04Z', 'assistant', 'Subagent work', 'tool_use', 'visible', 'agent-sub-1');

                INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json)
                VALUES
                  ('tc-1', 'a-1', 'sess-1', 'ZetaTool', 'default', '{"step":1}'),
                  ('tc-2', 'a-1', 'sess-1', 'MiddleTool', 'skill', '{"step":2}'),
                  ('tc-3', 'a-1', 'sess-1', 'AlphaTool', 'default', '{"step":3}'),
                  ('tc-sub', 'sub-m1', 'sess-1', 'SubTool', 'default', '{"sub":true}');

                INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error)
                VALUES
                  ('tc-1', 'u-1', 'sess-1', 'zeta ok', 0),
                  ('tc-sub', 'sub-m1', 'sess-1', 'sub ok', 0);

                INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, duration_ms, total_tokens)
                VALUES ('agent-sub-1', 'sess-1', 'tc-1', 'scout', 'Inspect host APIs', 420, 1500);
                """
            )
        }

        let actor = try ObeliskSQLiteActor(env: ["OBELISK_HOME": dir], homeDir: dir)

        let detail = try await actor.querySessionRows(SessionRowsInput(sessionId: "sess-1", limit: nil))
        XCTAssertEqual(detail.session?.id, "sess-1")
        // Includes `agent_id IS NULL` (`u-1`) AND child-as-session `agent_id == session_id` (`a-1`),
        // while excluding `visibility = 'hidden'` (`a-hidden`) and subagent `agent-sub-1` (`sub-m1`).
        XCTAssertEqual(detail.messages.map(\.uuid), ["u-1", "a-1"])
        XCTAssertEqual(detail.total_visible_messages, 2)
        XCTAssertFalse(detail.truncated)

        // Tool calls MUST be in `tc.rowid` insertion order: ZetaTool, MiddleTool, AlphaTool!
        XCTAssertEqual(detail.tool_calls.map(\.name), ["ZetaTool", "MiddleTool", "AlphaTool"])
        XCTAssertEqual(detail.subagents.map(\.agent_id), ["agent-sub-1"])

        // Bounded `limit: 1` marks `truncated = true` while reporting `total_visible_messages = 2`.
        let bounded = try await actor.querySessionRows(SessionRowsInput(sessionId: "sess-1", limit: 1))
        XCTAssertEqual(bounded.messages.map(\.uuid), ["u-1"])
        XCTAssertEqual(bounded.total_visible_messages, 2)
        XCTAssertTrue(bounded.truncated)

        // Subagent rows query loads `agent-sub-1` timeline + its tool calls/results.
        let subRows = try await actor.querySubagentRows(SubagentRowsInput(agentId: "agent-sub-1"))
        XCTAssertEqual(subRows.messages.map(\.uuid), ["sub-m1"])
        XCTAssertEqual(subRows.tool_calls.map(\.id), ["tc-sub"])
        XCTAssertEqual(subRows.tool_results.map(\.tool_use_id), ["tc-sub"])
    }

    // MARK: - 5. Dual-Compatible Memories, Symlink Security & NullCodable JSON `null`

    func testStock11ColumnMemoriesFileFallbackAndSymlinkEscapeRejection() async throws {
        let root = try makeTempDirectory(prefix: "obelisk-stock-mem-")
        let dbDir = ObeliskPaths.joinPosixPath(root, "db")
        let dbPath = ObeliskPaths.joinPosixPath(dbDir, "obelisk.sqlite")
        let projectDir = ObeliskPaths.joinPosixPath(root, "project-a")
        let memoriesDir = ObeliskPaths.joinPosixPath(projectDir, ".obelisk", "memories")
        let outsideDir = ObeliskPaths.joinPosixPath(root, "outside-secrets")

        try FileManager.default.createDirectory(atPath: memoriesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: outsideDir, withIntermediateDirectories: true)

        let validMemFile = ObeliskPaths.joinPosixPath(memoriesDir, "architecture.md")
        try Data("# Stock Memory\nVerified from disk fallback.".utf8)
            .write(to: URL(fileURLWithPath: validMemFile))

        let secretFile = ObeliskPaths.joinPosixPath(outsideDir, "secret.md")
        try Data("TOP SECRET OUTSIDE PROJECT ROOT".utf8)
            .write(to: URL(fileURLWithPath: secretFile))

        let symlinkEscapeFile = ObeliskPaths.joinPosixPath(memoriesDir, "escape.md")
        try FileManager.default.createSymbolicLink(
            atPath: symlinkEscapeFile,
            withDestinationPath: secretFile
        )

        let inProjectSrc = ObeliskPaths.joinPosixPath(projectDir, "src")
        try FileManager.default.createDirectory(atPath: inProjectSrc, withIntermediateDirectories: true)
        let inProjectCode = ObeliskPaths.joinPosixPath(inProjectSrc, "main.swift")
        try Data("let x = 1\n".utf8).write(to: URL(fileURLWithPath: inProjectCode))

        let fakeAppBundle = ObeliskPaths.joinPosixPath(projectDir, "Evil.app")
        try FileManager.default.createDirectory(atPath: fakeAppBundle, withIntermediateDirectories: true)

        try createSeededWALDatabase(at: dbPath, syncMemoryColumns: false) { db in
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, project_path, started_at, source)
                VALUES ('s-proj', 'Project A Session', 'proj-a', '\(projectDir)', '2026-12-17T03:00:00Z', 'claude');

                INSERT INTO memories (id, session_id, project, path, summary, created_at, deleted_at, deleted_reason)
                VALUES
                  ('mem-valid', 's-proj', 'proj-a', '\(validMemFile)', 'Architecture notes', '2026-12-17T03:10:00Z', NULL, NULL),
                  ('mem-escape', 's-proj', 'proj-a', '\(symlinkEscapeFile)', 'Symlink escape attempt', '2026-12-17T03:11:00Z', NULL, NULL),
                  ('mem-archived', 's-proj', 'proj-a', NULL, 'Old archived note', '2026-12-16T03:10:00Z', '2026-12-17T03:12:00Z', 'superseded');
                """
            )
        }

        let actor = try ObeliskSQLiteActor(env: ["OBELISK_HOME": dbDir], homeDir: root)

        let activeMems = try await actor.queryMemories(MemoriesInput(query: "", includeArchived: false, limit: 50))
        XCTAssertEqual(activeMems.active_count, 2)
        XCTAssertEqual(activeMems.archived_count, 1)
        XCTAssertEqual(activeMems.memories.map(\.id), ["mem-escape", "mem-valid"])
        // Stock 11-column DB projects `body == nil` and `updated_at == created_at`.
        let validRecord = activeMems.memories.first { $0.id == "mem-valid" }
        XCTAssertNil(validRecord?.body)
        XCTAssertEqual(validRecord?.updated_at, "2026-12-17T03:10:00Z")
        XCTAssertEqual(validRecord?.session_title, "Project A Session")

        // Validated on-disk markdown fallback succeeds (`resolved_from == .file`).
        let bodyOk = try await actor.readMemoryBody(MemoryBodyInput(id: "mem-valid"))
        XCTAssertEqual(bodyOk.resolved_from, .file)
        XCTAssertTrue(bodyOk.body?.contains("Verified from disk fallback.") == true)

        // Symlink pointing outside project root MUST be rejected (`resolved_from == .missing`).
        let bodyEscape = try await actor.readMemoryBody(MemoryBodyInput(id: "mem-escape"))
        XCTAssertEqual(bodyEscape.resolved_from, .missing)
        XCTAssertNil(bodyEscape.body)

        // Per-session `OpenFileRef` builds editor deep-link for regular in-root file,
        // and blocks symlink escapes, out-of-root paths, and `.app` directory bundles!
        let editorURL = try await actor.resolveOpenFileEditorURL(
            OpenFileRefInput(path: "src/main.swift", sessionId: "s-proj", line: 10, column: 3)
        )
        XCTAssertEqual(editorURL.scheme, "vscode")
        XCTAssertTrue(editorURL.absoluteString.hasSuffix("/src/main.swift:10:3"))

        do {
            _ = try await actor.resolveOpenFileEditorURL(
                OpenFileRefInput(path: symlinkEscapeFile, sessionId: "s-proj")
            )
            XCTFail("Expected symlink escape to be rejected by resolveOpenFileEditorURL")
        } catch {
            // Expected rejection.
        }

        do {
            _ = try await actor.resolveOpenFileEditorURL(
                OpenFileRefInput(path: fakeAppBundle, sessionId: "s-proj")
            )
            XCTFail("Expected .app bundle directory to be rejected by resolveOpenFileEditorURL")
        } catch {
            // Expected rejection.
        }
    }

    func testSyncReady13ColumnMemoriesAndNullCodableExplicitJsonNull() async throws {
        let dir = try makeTempDirectory(prefix: "obelisk-sync-mem-")
        let dbPath = ObeliskPaths.joinPosixPath(dir, "obelisk.sqlite")

        try createSeededWALDatabase(at: dbPath, syncMemoryColumns: true) { db in
            try execSQL(
                db,
                """
                INSERT INTO memories (id, session_id, project, path, summary, body, created_at, updated_at, deleted_at, deleted_reason)
                VALUES
                  ('sync-1', NULL, 'obelisk', '/virtual/note.md', 'Sync contract memory', 'Inline CRDT-ready markdown body', '2026-12-17T01:00:00Z', '2026-12-17T04:00:00Z', NULL, NULL),
                  ('sync-tomb', NULL, 'obelisk', NULL, 'Tombstoned sync memory', 'Archived inline body', '2026-12-16T01:00:00Z', '2026-12-17T03:00:00Z', '2026-12-17T03:30:00Z', 'merged');
                """
            )
        }

        let actor = try ObeliskSQLiteActor(env: ["OBELISK_HOME": dir], homeDir: dir)

        // Substring search on inline `body` + `includeArchived: true`.
        let mems = try await actor.queryMemories(
            MemoriesInput(query: "CRDT-ready", includeArchived: true, limit: 20)
        )
        XCTAssertEqual(mems.memories.map(\.id), ["sync-1"])
        XCTAssertEqual(mems.memories.first?.body, "Inline CRDT-ready markdown body")
        XCTAssertEqual(mems.memories.first?.updated_at, "2026-12-17T04:00:00Z")
        XCTAssertEqual(mems.active_count, 1)
        XCTAssertEqual(mems.archived_count, 1)

        let inlineBody = try await actor.readMemoryBody(MemoryBodyInput(id: "sync-1"))
        XCTAssertEqual(inlineBody.resolved_from, .inline)
        XCTAssertEqual(inlineBody.body, "Inline CRDT-ready markdown body")

        // Verify `NullCodable` ALWAYS emits explicit `"key":null` with default `JSONEncoder()`
        // (matching EffectSwiftUI's `NativeServiceRegistration` + Effect `Schema.NullOr`).
        let summaryWithNils = SessionSummary(
            id: "null-check-1",
            title: nil,
            project: nil,
            project_path: nil,
            started_at: "2026-12-17T00:00:00Z",
            ended_at: nil,
            git_branch: nil,
            version: nil,
            message_count: 1,
            jsonl_path: nil,
            source: "claude",
            fts_snippet: nil
        )
        let encodedData = try JSONEncoder().encode(summaryWithNils)
        let encodedJSON = String(decoding: encodedData, as: UTF8.self)
        XCTAssertTrue(encodedJSON.contains("\"title\":null"), "Missing explicit null title in \(encodedJSON)")
        XCTAssertTrue(encodedJSON.contains("\"fts_snippet\":null"), "Missing explicit null fts_snippet in \(encodedJSON)")
        XCTAssertTrue(encodedJSON.contains("\"ended_at\":null"), "Missing explicit null ended_at in \(encodedJSON)")

        let roundTripped = try JSONDecoder().decode(SessionSummary.self, from: encodedData)
        XCTAssertEqual(roundTripped, summaryWithNils)

        // Verify `EmptyServiceInput` accepts both `{}` and `null`.
        XCTAssertEqual(try JSONDecoder().decode(EmptyServiceInput.self, from: Data("{}".utf8)), EmptyServiceInput())
        XCTAssertEqual(try JSONDecoder().decode(EmptyServiceInput.self, from: Data("null".utf8)), EmptyServiceInput())
    }

    // MARK: - 6. Spotlight `.metadata_never_index` & `ObeliskBuildRunner`

    func testSpotlightExclusionToggleAndObeliskBuildRunner() async throws {
        let dir = try makeTempDirectory(prefix: "obelisk-spotlight-build-")
        let dataDir = ObeliskPaths.joinPosixPath(dir, "data")

        XCTAssertFalse(ObeliskPaths.isSpotlightExcluded(dataDir: dataDir))

        let enabled = ObeliskPaths.setSpotlightExcluded(true, dataDir: dataDir)
        XCTAssertTrue(enabled.excluded)
        XCTAssertNil(enabled.error)
        XCTAssertTrue(ObeliskPaths.posixPathExists(enabled.marker_path))
        XCTAssertTrue(ObeliskPaths.isSpotlightExcluded(dataDir: dataDir))

        let disabled = ObeliskPaths.setSpotlightExcluded(false, dataDir: dataDir)
        XCTAssertFalse(disabled.excluded)
        XCTAssertNil(disabled.error)
        XCTAssertFalse(ObeliskPaths.posixPathExists(disabled.marker_path))

        // Mock `obelisk` CLI executable returning stdout JSON envelopes (`ok` and `error`).
        let binDir = ObeliskPaths.joinPosixPath(dir, "bin")
        try FileManager.default.createDirectory(atPath: binDir, withIntermediateDirectories: true)
        let mockObelisk = ObeliskPaths.joinPosixPath(binDir, "obelisk")
        let expectedDb = ObeliskPaths.joinPosixPath(dataDir, "obelisk.sqlite")

        let okScript = """
            #!/usr/bin/env bash
            echo "Warning: skipped 1 corrupt line" >&2
            printf '{"ok":true,"db":"%s"}\\n' "\(expectedDb)"
            exit 0
            """
        try Data(okScript.utf8).write(to: URL(fileURLWithPath: mockObelisk))
        XCTAssertEqual(chmod(mockObelisk, 0o755), 0)

        let resolved = ObeliskBuildRunner.resolveObeliskExecutable(
            env: ["OBELISK_CLI_PATH": mockObelisk],
            homeDir: dir
        )
        XCTAssertEqual(resolved, mockObelisk)

        let childEnv = ObeliskBuildRunner.makeChildEnvironment(
            executablePath: mockObelisk,
            baseEnv: ["PATH": "/usr/bin:/bin"],
            homeDir: dir
        )
        XCTAssertTrue(childEnv["PATH"]?.hasPrefix(binDir + ":") == true)

        let okResult = await ObeliskBuildRunner.runBuild(
            env: ["OBELISK_CLI_PATH": mockObelisk, "PATH": "/usr/bin:/bin"],
            homeDir: dir
        )
        XCTAssertTrue(okResult.ok)
        XCTAssertEqual(okResult.db, expectedDb)
        XCTAssertNil(okResult.error)

        // Verify failure JSON printed to `stdout` (as `packages/cli/src/obelisk.ts` `fail()` does!).
        let errScript = """
            #!/usr/bin/env bash
            printf '{"error":"daemon_active: active Electron writer lease","stack":"..."}\\n'
            exit 1
            """
        try Data(errScript.utf8).write(to: URL(fileURLWithPath: mockObelisk))
        XCTAssertEqual(chmod(mockObelisk, 0o755), 0)

        let failResult = await ObeliskBuildRunner.runBuild(
            env: ["OBELISK_CLI_PATH": mockObelisk, "PATH": "/usr/bin:/bin"],
            homeDir: dir
        )
        XCTAssertFalse(failResult.ok)
        XCTAssertNil(failResult.db)
        XCTAssertEqual(failResult.error, "daemon_active: active Electron writer lease")
    }

    func testAtomicDatabaseReplacementWorkflowsSummariesAndRevealAllowlist() async throws {
        let root = try makeTempDirectory(prefix: "obelisk-inode-reveal-")
        let dbDir = ObeliskPaths.joinPosixPath(root, "home")
        let dbPath = ObeliskPaths.joinPosixPath(dbDir, "obelisk.sqlite")
        let projectDir = ObeliskPaths.joinPosixPath(root, "proj")
        try FileManager.default.createDirectory(atPath: projectDir, withIntermediateDirectories: true)
        let transcriptPath = ObeliskPaths.joinPosixPath(root, "sess-wf.jsonl")
        try Data("{}\n".utf8).write(to: URL(fileURLWithPath: transcriptPath))
        let outsidePath = ObeliskPaths.joinPosixPath(root, "unindexed.txt")
        try Data("unindexed\n".utf8).write(to: URL(fileURLWithPath: outsidePath))

        try createSeededWALDatabase(at: dbPath) { db in
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, project_path, jsonl_path, started_at, source)
                VALUES ('sess-wf', 'Workflow Session', 'proj', '\(projectDir)', '\(transcriptPath)', '2026-12-17T01:00:00Z', 'claude');

                INSERT INTO workflows (run_id, session_id, parent_tool_use_id, status, workflow_name, agent_count, duration_ms, total_tokens)
                VALUES ('run-1', 'sess-wf', 'tc-wf', 'completed', 'wave-review', 2, 1200, 4500);

                INSERT INTO workflow_agents (agent_id, run_id, session_id, agent_type, phase, label, state, duration_ms, tokens, tool_calls)
                VALUES
                  ('wa-1', 'run-1', 'sess-wf', 'scout', '1', 'Scout', 'done', 500, 2000, 3),
                  ('wa-2', 'run-1', 'sess-wf', 'author', '2', 'Author', 'done', 700, 2500, 5);

                INSERT INTO summaries (id, session_id, timestamp, source, content, visibility)
                VALUES
                  ('sum-vis', 'sess-wf', '2026-12-17T01:10:00Z', 'claude', 'Visible summary', 'visible'),
                  ('sum-hid', 'sess-wf', '2026-12-17T01:11:00Z', 'claude', 'Hidden summary', 'hidden');
                """
            )
        }

        let actor = try ObeliskSQLiteActor(env: ["OBELISK_HOME": dbDir], homeDir: root)
        let rows = try await actor.querySessionRows(SessionRowsInput(sessionId: "sess-wf"))
        XCTAssertEqual(rows.workflows.map(\.run_id), ["run-1"])
        XCTAssertEqual(rows.workflow_agents.map(\.agent_id), ["wa-1", "wa-2"])
        XCTAssertEqual(rows.summaries.map(\.id), ["sum-vis"])

        // Reveal allowlist permits `dbPath`, `project_path`, and `jsonl_path`, and rejects arbitrary unindexed paths.
        let revealedDb = try await actor.resolveRevealTarget(RevealPathInput(path: dbPath))
        XCTAssertEqual(revealedDb, ObeliskPaths.posixRealpath(dbPath))
        let revealedJsonl = try await actor.resolveRevealTarget(
            RevealPathInput(path: transcriptPath, sessionId: "sess-wf")
        )
        XCTAssertEqual(revealedJsonl, ObeliskPaths.posixRealpath(transcriptPath))

        do {
            _ = try await actor.resolveRevealTarget(RevealPathInput(path: outsidePath))
            XCTFail("Expected unindexed path to be rejected by resolveRevealTarget")
        } catch {
            // Expected rejection.
        }

        // Replace `obelisk.sqlite` atomically via rename (changing inode) and assert actor reopens transparently!
        // Checkpoint `stagedDbPath` first because Apple's system `libsqlite3.dylib` sets
        // `SQLITE_FCNTL_PERSIST_WAL = 1` by default (keeping pages in `-wal` across `sqlite3_close`).
        let stagedDbPath = ObeliskPaths.joinPosixPath(root, "staged-obelisk.sqlite")
        try createSeededWALDatabase(at: stagedDbPath) { db in
            try execSQL(
                db,
                """
                INSERT INTO sessions (id, title, project, started_at, source)
                VALUES ('sess-replaced', 'Replaced Inode Session', 'proj', '2026-12-17T05:00:00Z', 'codex');
                PRAGMA wal_checkpoint(TRUNCATE);
                """
            )
        }
        // Remove old WAL/SHM and atomically rename staged DB over `dbPath`.
        _ = unlink(dbPath + "-wal")
        _ = unlink(dbPath + "-shm")
        XCTAssertEqual(rename(stagedDbPath, dbPath), 0)

        let afterSwap = try await actor.queryCatalogue(CatalogueInput())
        XCTAssertEqual(afterSwap.sessions.map(\.id), ["sess-replaced"])
    }
}
