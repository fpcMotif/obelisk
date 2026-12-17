// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
import ObeliskLoomCore
#if os(macOS)
import Darwin
#else
import Glibc
#endif

final class SQLiteSafetyTests: XCTestCase {
    func testMissingDatabaseReturnsFalseAndNeverCreatesFilesOnDisk() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-missing-db")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Case 1: dataDir does not even exist yet.
        let uncreatedDataDir = tempDir.appendingPathComponent("nonexistent-data-dir", isDirectory: true)
        let paths = ObeliskPaths.forExplicitDatabase(
            dbPath: uncreatedDataDir.appendingPathComponent("obelisk.sqlite").path,
            homeDir: tempDir.path
        )

        let db = ObeliskDatabase(paths: paths)
        XCTAssertFalse(try db.openIfNeeded())
        XCTAssertFalse(db.isOpen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.dbPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.writerLockPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: uncreatedDataDir.path))

        // Case 2: dataDir exists, obelisk.sqlite is absent; HostDispatcher bootstrap stays read-only.
        let existingDataDir = tempDir.appendingPathComponent("empty-data-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDataDir, withIntermediateDirectories: true)
        let existingDirPaths = ObeliskPaths.forExplicitDatabase(
            dbPath: existingDataDir.appendingPathComponent("obelisk.sqlite").path,
            homeDir: tempDir.path
        )
        let dispatcher = HostDispatcher(paths: existingDirPaths)
        let initial = try dispatcher.buildInitialState()
        XCTAssertEqual(initial["initialized"]?.asBool, false)
        XCTAssertEqual(initial["totalSessions"]?.asInt, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: existingDirPaths.dbPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: existingDirPaths.writerLockPath))
    }

    func testConcurrentWriterHoldingWriterLeaseAndActiveWalTransactionsNeverBlocksReadsOrTouchesHeartbeat() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-wal-concurrency")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, optionalWriter) = try SeededDatabaseFixture.createStandardCorpus(
            in: tempDir,
            keepWriterOpen: true
        )
        let mainWriter = try XCTUnwrap(optionalWriter)
        defer { mainWriter.close() }

        // Precondition: writer.lock.sqlite has NOT been created yet.
        XCTAssertFalse(FileManager.default.fileExists(atPath: corpus.writerLockPath))

        let paths = ObeliskPaths.forExplicitDatabase(dbPath: corpus.dbPath, homeDir: corpus.homeDir.path)
        let reader = ObeliskDatabase(paths: paths)
        defer { reader.close() }

        XCTAssertTrue(try reader.openIfNeeded())
        XCTAssertTrue(reader.isOpen)
        XCTAssertFalse(reader.isImmutableConnection)

        // Zero-interference check #1: Opening and querying ObeliskDatabase NEVER creates writer.lock.sqlite.
        _ = try reader.queryStats()
        _ = try reader.queryCatalogue()
        _ = try reader.searchMessages(query: "writer-lease")
        _ = try reader.loadSessionDetail(sessionId: "sess-claude-rich")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: corpus.writerLockPath),
            "ObeliskDatabase must NEVER open or create writer.lock.sqlite"
        )

        // Zero-interference check #2: ObeliskDatabase NEVER writes __app_heartbeat__ or __app_last_successful_build__.
        let heartbeatCountBefore = try mainWriter.queryScalarInt(
            "SELECT COUNT(*) FROM index_state WHERE jsonl_path IN ('__app_heartbeat__', '__app_last_successful_build__');"
        )
        XCTAssertEqual(heartbeatCountBefore, 0)

        // Simulate an active CLI/daemon indexer holding BEGIN IMMEDIATE on writer.lock.sqlite.
        let leaseWriter = try TestSQLiteWriter(path: corpus.writerLockPath)
        defer {
            try? leaseWriter.exec("ROLLBACK;")
            leaseWriter.close()
        }
        try leaseWriter.enableWAL()
        try leaseWriter.exec("CREATE TABLE IF NOT EXISTS writer_lease (holder TEXT PRIMARY KEY, acquired_at INTEGER);")
        try leaseWriter.exec("BEGIN IMMEDIATE;")
        try leaseWriter.run("INSERT OR REPLACE INTO writer_lease VALUES ('cli-indexer', 1765965600);")

        // Simultaneously hold an active uncommitted WAL write transaction on obelisk.sqlite!
        try mainWriter.exec("BEGIN IMMEDIATE;")
        try mainWriter.run("""
        INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
        VALUES ('sess-live-wal', 'Concurrent WAL Append Session', 'alpha-app', ?, '2026-12-17T12:00:00.000Z', '2026-12-17T12:01:00.000Z', 'claude', 1);
        """, [.text(corpus.projectAlphaDir.path)])
        try mainWriter.run("""
        INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
        VALUES ('m-live-wal-1', 'sess-live-wal', 'user', 'user', '2026-12-17T12:00:01.000Z', 'concurrent_wal_live_token_777', 'text', 0, 'visible', 'claude');
        """)

        // While BOTH BEGIN IMMEDIATE transactions are uncommitted, ObeliskDatabase reads its WAL snapshot without blocking!
        let snapshotStats = try reader.queryStats()
        XCTAssertEqual(snapshotStats.totalSessions, 8, "Uncommitted WAL write must not block or leak into snapshot")
        let snapshotDetail = try XCTUnwrap(try reader.loadSessionDetail(sessionId: "sess-claude-rich"))
        XCTAssertEqual(snapshotDetail.id, "sess-claude-rich")

        // Commit the WAL write on obelisk.sqlite while writer.lock.sqlite STILL holds BEGIN IMMEDIATE!
        try mainWriter.exec("COMMIT;")

        // Existing read-only connection immediately observes the committed WAL frame without touching writer.lock.sqlite.
        let postCommitStats = try reader.queryStats()
        XCTAssertEqual(postCommitStats.totalSessions, 9)
        let liveHits = try reader.searchMessages(query: "concurrent_wal_live_token_777")
        XCTAssertEqual(liveHits.count, 1)
        XCTAssertEqual(liveHits.first?.sessionId, "sess-live-wal")

        // Verify query_only = ON is genuinely enforced and index_state still has zero heartbeat rows.
        let heartbeatCountAfter = try mainWriter.queryScalarInt(
            "SELECT COUNT(*) FROM index_state WHERE jsonl_path IN ('__app_heartbeat__', '__app_last_successful_build__');"
        )
        XCTAssertEqual(heartbeatCountAfter, 0)
    }

    func testCleanlyClosedWalDatabaseInReadOnlyDirectorySucceedsViaImmutableFallback() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-immutable-ro")
        let roDir = tempDir.appendingPathComponent("readonly-data", isDirectory: true)
        let roDbPath = roDir.appendingPathComponent("obelisk.sqlite").path
        defer {
            _ = chmod(roDir.path, 0o755)
            _ = chmod(roDbPath, 0o644)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Create a real WAL-mode database, seed schema + data, checkpoint, and close cleanly
        // so SQLite removes `-wal` and `-shm` while header bytes 18..19 remain 2 (WAL).
        do {
            let writer = try TestSQLiteWriter(path: roDbPath)
            try writer.enableWAL()
            try writer.exec(try SeededDatabaseFixture.loadUpstreamSchemaSQL())
            try writer.run("""
            INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
            VALUES ('sess-immutable-1', 'Read-only directory WAL session', 'ro-proj', '/tmp/ro-proj', '2026-12-17T10:00:00.000Z', '2026-12-17T10:05:00.000Z', 'claude', 1);
            """)
            try writer.run("""
            INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
            VALUES ('m-imm-1', 'sess-immutable-1', 'user', 'user', '2026-12-17T10:00:01.000Z', 'immutable_fallback_search_token', 'text', 0, 'visible', 'claude');
            """)
            try writer.checkpointTruncate()
            writer.close()
        }

        // Remove -wal / -shm if checkpoint left a 0-byte file, simulating a cleanly closed / copied WAL DB.
        try? FileManager.default.removeItem(atPath: "\(roDbPath)-wal")
        try? FileManager.default.removeItem(atPath: "\(roDbPath)-shm")
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(roDbPath)-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(roDbPath)-shm"))

        // Confirm SQLite file header bytes 18 and 19 equal 2 (WAL format).
        let headerBytes = try Data(contentsOf: URL(fileURLWithPath: roDbPath))
        XCTAssertGreaterThanOrEqual(headerBytes.count, 24)
        XCTAssertEqual(headerBytes[18], 2, "Expected WAL write version (2) in SQLite header")
        XCTAssertEqual(headerBytes[19], 2, "Expected WAL read version (2) in SQLite header")

        // Lock down DB file to 0444 and containing directory to 0555.
        XCTAssertEqual(chmod(roDbPath, 0o444), 0)
        XCTAssertEqual(chmod(roDir.path, 0o555), 0)

        let db = ObeliskDatabase(dbPath: roDbPath)
        defer { db.close() }

        XCTAssertTrue(try db.openIfNeeded(), "ObeliskDatabase must fall back to ?immutable=1 in 0555 directory")
        XCTAssertTrue(db.isImmutableConnection, "Expected ?immutable=1 fallback connection to be active")

        let catalogue = try db.queryCatalogue()
        XCTAssertEqual(catalogue.totalCount, 1)
        XCTAssertEqual(catalogue.sessions.first?.id, "sess-immutable-1")

        let hits = try db.searchMessages(query: "immutable_fallback_search_token")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.messageUuid, "m-imm-1")

        let detail = try XCTUnwrap(try db.loadSessionDetail(sessionId: "sess-immutable-1"))
        XCTAssertEqual(detail.items.count, 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(roDbPath)-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(roDbPath)-shm"))
    }

    func testAtomicRenameReplacementIsDetectedAndReopensNewDatabaseInode() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-atomic-replace")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let paths = ObeliskPaths.forExplicitDatabase(dbPath: corpus.dbPath, homeDir: corpus.homeDir.path)
        let dispatcher = HostDispatcher(paths: paths)

        let initialBootstrap = try dispatcher.invoke("obelisk.bootstrap")
        XCTAssertEqual(initialBootstrap["totalSessions"]?.asInt, 8)
        XCTAssertFalse(dispatcher.pollFilesystemChange(), "No change should be reported when files are untouched")

        // Build a brand-new replacement database in a separate staging path (distinct inode),
        // then atomically rename it onto paths.dbPath (simulating `obelisk --build` replaceDbWithTemp).
        let stagedDbPath = tempDir.appendingPathComponent("staging/obelisk.sqlite.new").path
        do {
            let writer = try TestSQLiteWriter(path: stagedDbPath)
            try writer.enableWAL()
            try writer.exec(try SeededDatabaseFixture.loadUpstreamSchemaSQL())
            try writer.run("""
            INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
            VALUES ('sess-after-rebuild', 'Rebuilt Corpus Session V2', 'v2-proj', ?, '2026-12-17T13:00:00.000Z', '2026-12-17T13:05:00.000Z', 'codex', 1);
            """, [.text(corpus.projectAlphaDir.path)])
            try writer.run("""
            INSERT INTO messages (uuid, session_id, type, role, timestamp, text, content_type, is_meta, visibility, source)
            VALUES ('m-v2-1', 'sess-after-rebuild', 'assistant', 'assistant', '2026-12-17T13:00:02.000Z', 'rebuilt_atomic_inode_token', 'text', 0, 'visible', 'codex');
            """)
            try writer.checkpointTruncate()
            writer.close()
        }

        try? FileManager.default.removeItem(atPath: "\(corpus.dbPath)-wal")
        try? FileManager.default.removeItem(atPath: "\(corpus.dbPath)-shm")
        XCTAssertEqual(rename(stagedDbPath, corpus.dbPath), 0, "POSIX atomic rename failed")

        XCTAssertTrue(
            dispatcher.pollFilesystemChange(),
            "pollFilesystemChange() must detect inode replacement after atomic rename"
        )

        let refreshedBootstrap = try dispatcher.invoke("obelisk.bootstrap")
        XCTAssertEqual(refreshedBootstrap["totalSessions"]?.asInt, 1)
        let sessions = try XCTUnwrap(refreshedBootstrap["sessions"]?.asList)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?["id"]?.asString, "sess-after-rebuild")

        let loadedV2 = try dispatcher.invoke("obelisk.loadSession", args: [.string("sess-after-rebuild")])
        XCTAssertEqual(loadedV2["found"]?.asBool, true)
        XCTAssertEqual(loadedV2["title"]?.asString, "Rebuilt Corpus Session V2")
    }
}
