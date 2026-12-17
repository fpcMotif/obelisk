// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
import ObeliskLoomCore

final class MemoriesAndSyncSeamTests: XCTestCase {
    func testSha256HasherMatchesFips180_4Vectors() {
        XCTAssertEqual(
            SHA256Hasher.hexDigest(of: ""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            SHA256Hasher.hexDigest(of: "abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testStage1MemoriesActiveArchivedFilteringDiskMarkdownFallbackUpdatedAtAndMissingFileSafety() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-memories-stage1")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        // 1. Active tab (`deleted_at IS NULL`) vs Archived tab (`deleted_at IS NOT NULL`).
        let activeRes = try db.queryMemories(view: "active")
        XCTAssertEqual(activeRes.activeCount, 2)
        XCTAssertEqual(activeRes.archivedCount, 1)
        XCTAssertEqual(activeRes.memories.map(\.id), ["mem-alpha-active", "mem-missing-disk-file"])
        XCTAssertTrue(activeRes.memories.allSatisfy { !$0.isArchived })

        // 2. Disk markdown body fallback + SHA-256 contentHash + updatedAt == createdAt on active Stage 1 record.
        let activeMem = try XCTUnwrap(try db.loadMemoryDetail(memoryId: "mem-alpha-active"))
        XCTAssertEqual(activeMem.sessionId, "sess-claude-rich")
        XCTAssertEqual(activeMem.sessionTitle, "Refactor WAL & FTS5 search 100%_safe")
        XCTAssertEqual(activeMem.project, "alpha-app")
        XCTAssertEqual(activeMem.body, corpus.activeMemoryMarkdownBody)
        XCTAssertEqual(activeMem.bodySource, "disk")
        XCTAssertEqual(activeMem.createdAt, "2026-12-17T10:31:00.000Z")
        XCTAssertEqual(activeMem.updatedAt, "2026-12-17T10:31:00.000Z")
        XCTAssertNil(activeMem.deletedAt)
        XCTAssertEqual(
            activeMem.contentHash,
            SHA256Hasher.hexDigest(of: corpus.activeMemoryMarkdownBody)
        )
        XCTAssertEqual(activeMem.anchors.count, 1)
        XCTAssertEqual(activeMem.anchors.first?.label, "main.swift")
        XCTAssertEqual(activeMem.anchors.first?.path, "src/main.swift")

        // 3. Missing disk file and malformed JSON anchors degrade cleanly without throwing.
        let missingFileMem = try XCTUnwrap(try db.loadMemoryDetail(memoryId: "mem-missing-disk-file"))
        XCTAssertNil(missingFileMem.body)
        XCTAssertEqual(missingFileMem.bodySource, "missing")
        XCTAssertNil(missingFileMem.contentHash)
        XCTAssertTrue(missingFileMem.anchors.isEmpty)

        // 4. Archived tab: tombstone `deleted_at` bumps `updatedAt` via COALESCE(deleted_at, created_at).
        let archivedRes = try db.queryMemories(view: "archived")
        XCTAssertEqual(archivedRes.memories.map(\.id), ["mem-beta-archived"])
        let archivedMem = archivedRes.memories[0]
        XCTAssertTrue(archivedMem.isArchived)
        XCTAssertEqual(archivedMem.createdAt, "2026-12-16T09:00:00.000Z")
        XCTAssertEqual(archivedMem.deletedAt, "2026-12-17T11:30:00.000Z")
        XCTAssertEqual(
            archivedMem.updatedAt,
            "2026-12-17T11:30:00.000Z",
            "Stage 1 tombstone updatedAt must fall back to COALESCE(deleted_at, created_at)"
        )
        XCTAssertEqual(archivedMem.deletedReason, "Superseded by Track 3 design")

        // 5. Project & text query filtering (searches summary, path, and loaded markdown body).
        let bodyFiltered = try db.queryMemories(view: "active", project: "alpha-app", query: "SQLITE_OPEN_NOMUTEX")
        XCTAssertEqual(bodyFiltered.memories.map(\.id), ["mem-alpha-active"])
    }

    func testStage3MigratedMemoriesTableLoadsInlineBodyAndSyncMetadataWithoutLocalFile() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-memories-stage3")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stage3DbPath = try SeededDatabaseFixture.createStage3MigratedDatabase(in: tempDir)
        let db = ObeliskDatabase(dbPath: stage3DbPath)
        defer { db.close() }

        let res = try db.queryMemories(view: "active")
        XCTAssertEqual(res.activeCount, 1)
        XCTAssertEqual(res.archivedCount, 0)

        let synced = try XCTUnwrap(try db.loadMemoryDetail(memoryId: "mem-stage3-remote"))
        let remotePath = try XCTUnwrap(synced.path)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: remotePath),
            "Stage 3 cross-machine memory path must NOT exist locally on disk"
        )
        XCTAssertEqual(synced.bodySource, "sqlite")
        XCTAssertEqual(synced.body, "# Synced Inline Memory\n\nBody stored directly in SQLite `memories.body`.")
        XCTAssertEqual(synced.createdAt, "2026-12-17T11:00:00.000Z")
        XCTAssertEqual(synced.updatedAt, "2026-12-17T12:15:00.000Z")
        XCTAssertEqual(synced.contentHash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(synced.syncVersion, 42)
    }

    func testHardTrack3PrivacyNegativeAssertionZeroNonMemoryLeakageAndSecretPolicyEnforcement() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-sync-privacy")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Plant `SECRET_TRANSCRIPT_PAYLOAD_DO_NOT_SYNC` across sessions, messages, tool_calls,
        // tool_results, subagents, workflows, summaries, and index_state!
        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(
            in: tempDir,
            includeSensitiveMarkers: true
        )
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        // Confirm the sensitive marker IS genuinely present inside the database's transcript tables.
        let sanitySearch = try db.searchMessages(query: SeededDatabaseFixture.sensitiveMarker)
        XCTAssertFalse(sanitySearch.isEmpty, "Precondition: sensitive marker must exist in transcript tables")

        // Run the Track 3 sync boundary: loadMemoriesForSync() -> MemorySyncSeam.serializePushPayload(...)
        let syncRecords = try db.loadMemoriesForSync()
        XCTAssertEqual(syncRecords.count, 3)

        let payloadData = try MemorySyncSeam.serializePushPayload(
            records: syncRecords,
            secretPolicy: .reject,
            prettyPrinted: true
        )
        let payloadString = String(decoding: payloadData, as: UTF8.self)

        // HARD NEGATIVE PRIVACY ASSERTIONS:
        // 1. ZERO occurrences of the sensitive transcript marker planted across all 8 non-memory tables!
        XCTAssertFalse(
            payloadString.contains(SeededDatabaseFixture.sensitiveMarker),
            "PRIVACY VIOLATION: Non-memory table data leaked into MemorySyncSeam push payload!"
        )
        // 2. Machine-local filesystem paths and session identifiers/titles are stripped from push payloads!
        XCTAssertFalse(
            payloadString.contains(corpus.projectAlphaDir.path),
            "Machine-local filesystem path must not be included in MemorySyncSeam push payload"
        )
        XCTAssertFalse(
            payloadString.contains("sess-claude-rich"),
            "Session IDs must not be included in MemorySyncSeam push payload"
        )
        XCTAssertFalse(
            payloadString.contains("100%_safe"),
            "Joined session titles must not be included in MemorySyncSeam push payload"
        )

        // 3. Verify envelope structure & archived tombstone clears body/contentHash while preserving deletedAt.
        let envelope = try JSONDecoder().decode(MemorySyncEnvelope.self, from: payloadData)
        XCTAssertEqual(envelope.itemCount, 3)
        let tombstone = try XCTUnwrap(envelope.items.first(where: { $0.id == "mem-beta-archived" }))
        XCTAssertTrue(tombstone.isTombstone)
        XCTAssertEqual(tombstone.deletedAt, "2026-12-17T11:30:00.000Z")
        XCTAssertNil(tombstone.body)
        XCTAssertNil(tombstone.contentHash)

        // 4. Pre-push secret detection (.reject throws, .redact scrubs & recomputes contentHash) + sinceSyncVersion cursor.
        let dirtyRecord = MemoryRecord(
            id: "mem-with-secret",
            project: "alpha-app",
            summary: "Contains token ghp_1234567890abcdefghijklmnopqrstuvwx",
            body: "Key is sk-ant-api03-abcdefghijklmnopqrstuvwxyz012345",
            bodySource: "sqlite",
            createdAt: "2026-12-17T12:00:00.000Z",
            updatedAt: "2026-12-17T12:00:00.000Z",
            syncVersion: 10
        )
        let olderCleanRecord = MemoryRecord(
            id: "mem-old-synced",
            project: "alpha-app",
            summary: "Already synced version 5",
            body: "Clean durable architectural note.",
            bodySource: "sqlite",
            createdAt: "2026-12-17T11:00:00.000Z",
            updatedAt: "2026-12-17T11:00:00.000Z",
            syncVersion: 5
        )

        XCTAssertThrowsError(
            try MemorySyncSeam.preparePushEnvelope(
                records: [olderCleanRecord, dirtyRecord],
                sinceSyncVersion: 5,
                secretPolicy: .reject
            )
        ) { error in
            guard case let MemorySyncError.unredactedSecretDetected(memoryId, _) = error else {
                XCTFail("Expected MemorySyncError.unredactedSecretDetected, got \(error)")
                return
            }
            XCTAssertEqual(memoryId, "mem-with-secret")
        }

        let redactedEnvelope = try MemorySyncSeam.preparePushEnvelope(
            records: [olderCleanRecord, dirtyRecord],
            sinceSyncVersion: 5,
            secretPolicy: .redact
        )
        XCTAssertEqual(redactedEnvelope.itemCount, 1, "sinceSyncVersion: 5 must filter out syncVersion <= 5")
        XCTAssertEqual(redactedEnvelope.maxSyncVersion, 10)
        XCTAssertGreaterThanOrEqual(redactedEnvelope.redactedCount, 2)
        XCTAssertFalse(redactedEnvelope.items[0].summary?.contains("ghp_") ?? true)
        XCTAssertFalse(redactedEnvelope.items[0].body?.contains("sk-ant-") ?? true)
        XCTAssertTrue(redactedEnvelope.items[0].body?.contains("[REDACTED]") == true)
    }
}
