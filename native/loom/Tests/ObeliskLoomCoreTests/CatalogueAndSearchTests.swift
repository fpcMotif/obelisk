// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
import ObeliskLoomCore

final class CatalogueAndSearchTests: XCTestCase {
    func testCatalogueOrderingTimestampTieBreakNormalVsQuietSplitAndPagination() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-catalogue")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        // Default descending order: COALESCE(ended_at, started_at) DESC, id DESC.
        // Note: sess-tie-a (started_at=08:00, ended_at=NULL) and sess-tie-b (ended_at=08:00)
        // tie on effective timestamp 08:00:00.000Z, so sess-tie-b MUST precede sess-tie-a!
        let descResult = try db.queryCatalogue(sortDesc: true)
        XCTAssertEqual(descResult.totalCount, 6)
        XCTAssertEqual(descResult.quietCount, 2)
        XCTAssertFalse(descResult.hasMore)
        XCTAssertEqual(
            descResult.sessions.map(\.id),
            [
                "sess-claude-rich",
                "sess-wildcard-trap",
                "sess-tie-b",
                "sess-tie-a",
                "sess-child-agent",
                "sess-null-source",
            ]
        )

        // Quiet sessions (NULL or empty title) are separated into quietList and ordered DESC too.
        XCTAssertEqual(descResult.quietList.map(\.id), ["sess-quiet-null", "sess-quiet-empty"])
        XCTAssertTrue(descResult.quietList.allSatisfy(\.isQuiet))
        XCTAssertTrue(descResult.quietList.allSatisfy { $0.title == "(untitled)" })

        // Ascending order flips BOTH keys: COALESCE(ended_at, started_at) ASC, id ASC.
        let ascResult = try db.queryCatalogue(sortDesc: false)
        XCTAssertEqual(
            ascResult.sessions.map(\.id),
            [
                "sess-null-source",
                "sess-child-agent",
                "sess-tie-a",
                "sess-tie-b",
                "sess-wildcard-trap",
                "sess-claude-rich",
            ]
        )

        // Pagination check.
        let page1 = try db.queryCatalogue(limit: 2, offset: 0)
        XCTAssertEqual(page1.sessions.map(\.id), ["sess-claude-rich", "sess-wildcard-trap"])
        XCTAssertTrue(page1.hasMore)

        let page3 = try db.queryCatalogue(limit: 2, offset: 4)
        XCTAssertEqual(page3.sessions.map(\.id), ["sess-child-agent", "sess-null-source"])
        XCTAssertFalse(page3.hasMore)
    }

    func testCatalogueSourceProjectAndLiteralWildcardContainsFilters() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-catalogue-filters")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        // Source filter "claude" MUST include legacy NULL-source rows via COALESCE(source, 'claude') = 'claude'.
        let claudeOnly = try db.queryCatalogue(source: "claude")
        XCTAssertEqual(claudeOnly.sessions.map(\.id), ["sess-claude-rich", "sess-null-source"])
        XCTAssertEqual(claudeOnly.quietCount, 1)
        XCTAssertEqual(claudeOnly.quietList.map(\.id), ["sess-quiet-null"])

        // Source filter "all" returns everything.
        let allSources = try db.queryCatalogue(source: "all")
        XCTAssertEqual(allSources.totalCount, 6)
        XCTAssertEqual(allSources.quietCount, 2)

        // Project filter.
        let betaOnly = try db.queryCatalogue(project: "beta-engine")
        XCTAssertEqual(betaOnly.sessions.map(\.id), ["sess-tie-b", "sess-tie-a"])
        XCTAssertEqual(betaOnly.quietCount, 0)

        // catalogue_contains UDF: case-insensitive literal substring matching where `%` and `_` are LITERAL!
        // "sess-claude-rich" has title "... 100%_safe" and branch "feat/wal_100%".
        // "sess-wildcard-trap" has title "... 1000Xsafe" and branch "feat/walX1000" (would match SQL LIKE!).
        let literalTitleMatch = try db.queryCatalogue(filterText: "  100%_SAFE  ")
        XCTAssertEqual(
            literalTitleMatch.sessions.map(\.id),
            ["sess-claude-rich"],
            "catalogue_contains must treat % and _ as literal characters, not SQL LIKE wildcards"
        )

        let literalBranchMatch = try db.queryCatalogue(filterText: "WAL_100%")
        XCTAssertEqual(literalBranchMatch.sessions.map(\.id), ["sess-claude-rich"])

        let projectSubstringMatch = try db.queryCatalogue(filterText: "BETA-ENGINE")
        XCTAssertEqual(projectSubstringMatch.sessions.map(\.id), ["sess-tie-b", "sess-tie-a"])
    }

    func testProjectsSourcesStatsAndNoiseFolding() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-projects-stats")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        let sources = try db.querySources()
        XCTAssertEqual(sources, ["antigravity", "claude", "codex", "kimi", "pi"])

        let stats = try db.queryStats()
        XCTAssertEqual(stats.totalSessions, 8)
        XCTAssertEqual(stats.quietSessions, 2)
        XCTAssertEqual(stats.activeMemories, 2)
        XCTAssertEqual(stats.archivedMemories, 1)

        let claudeStats = try db.queryStats(source: "claude")
        XCTAssertEqual(claudeStats.totalSessions, 3) // sess-claude-rich + sess-null-source + sess-quiet-null
        XCTAssertEqual(claudeStats.quietSessions, 1)

        let projects = try db.queryProjects()
        let alphaProj = try XCTUnwrap(projects.first(where: { $0.id == "alpha-app" }))
        XCTAssertEqual(alphaProj.sessionCount, 4)
        XCTAssertFalse(alphaProj.isNoise)

        let betaProj = try XCTUnwrap(projects.first(where: { $0.id == "beta-engine" }))
        XCTAssertEqual(betaProj.sessionCount, 2)
        XCTAssertFalse(betaProj.isNoise)

        let connNoiseProj = try XCTUnwrap(projects.first(where: { $0.id == "od-conn-test-1" }))
        XCTAssertEqual(connNoiseProj.sessionCount, 1)
        XCTAssertTrue(connNoiseProj.isNoise)

        let hexNoiseProj = try XCTUnwrap(projects.first(where: { $0.id == "deadbeef0123" }))
        XCTAssertEqual(hexNoiseProj.sessionCount, 1)
        XCTAssertTrue(hexNoiseProj.isNoise)
    }

    func testFts5SearchPhraseMultiWordHyphenFallbackVisibilityMetaExclusionsAndSubagentHits() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-fts5")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let db = ObeliskDatabase(dbPath: corpus.dbPath)
        defer { db.close() }

        // 1. Exact FTS5 phrase match.
        let phraseHits = try db.searchMessages(query: "\"alpha beta gamma\"")
        XCTAssertEqual(phraseHits.map(\.messageUuid), ["m-02-user"])
        XCTAssertEqual(phraseHits.first?.sessionId, "sess-claude-rich")
        XCTAssertEqual(phraseHits.first?.role, "user")
        XCTAssertTrue(phraseHits.first?.snippet.contains("alpha beta gamma") == true)

        // 2. Multi-word match.
        let multiWordHits = try db.searchMessages(query: "verify concurrency")
        XCTAssertEqual(multiWordHits.map(\.messageUuid), ["m-02-user"])

        // 3. Hyphenated token fallback (`writer-lease` triggers FTS5 column/operator error if unescaped,
        //    falling back cleanly to `buildSafeFtsQuery` `"writer" "lease"`).
        let hyphenHits = try db.searchMessages(query: "writer-lease")
        XCTAssertEqual(Set(hyphenHits.map(\.messageUuid)), Set(["m-02-user", "m-pi-1"]))

        // Unbalanced quotes / punctuation also recover via buildSafeFtsQuery without throwing.
        let malformedSyntaxHits = try db.searchMessages(query: "\"verify: writer-lease???")
        XCTAssertEqual(malformedSyntaxHits.map(\.messageUuid), ["m-02-user"])
        XCTAssertEqual(try db.searchMessages(query: "--- ??? !!!").count, 0)

        // buildSafeFtsQuery caps at 12 quoted tokens.
        let safe15 = ObeliskDatabase.buildSafeFtsQuery("t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13 t14 t15")
        XCTAssertEqual(
            safe15,
            "\"t1\" \"t2\" \"t3\" \"t4\" \"t5\" \"t6\" \"t7\" \"t8\" \"t9\" \"t10\" \"t11\" \"t12\""
        )

        // 4. Excludes is_meta = 1, visibility = 'hidden', and visibility = 'inactive'.
        XCTAssertTrue(
            try db.searchMessages(query: "meta_only_token_xyz").isEmpty,
            "is_meta = 1 messages must be excluded from FTS5 search hits"
        )
        XCTAssertTrue(
            try db.searchMessages(query: "hidden_secret_token_999").isEmpty,
            "hidden messages must be excluded from FTS5 search hits"
        )
        XCTAssertTrue(
            try db.searchMessages(query: "inactive_branch_token_888").isEmpty,
            "inactive messages must be excluded from FTS5 search hits"
        )

        // 5. Respects source and project filters (including NULL source coalescing to 'claude').
        let piFiltered = try db.searchMessages(query: "writer-lease", source: "pi")
        XCTAssertEqual(piFiltered.map(\.messageUuid), ["m-pi-1"])
        XCTAssertEqual(piFiltered.first?.project, "beta-engine")

        let alphaFiltered = try db.searchMessages(query: "writer-lease", project: "alpha-app")
        XCTAssertEqual(alphaFiltered.map(\.messageUuid), ["m-02-user"])

        let nullSourceClaudeHit = try db.searchMessages(query: "null source", source: "claude")
        XCTAssertEqual(nullSourceClaudeHit.map(\.messageUuid), ["m-legacy-null-source-1"])

        // 6. Includes subagent message hits with agentId, while child-session main timeline normalizes agentId to "".
        let subagentHits = try db.searchMessages(query: "subagent_unique_search_token")
        XCTAssertEqual(subagentHits.count, 1)
        XCTAssertEqual(subagentHits.first?.sessionId, "sess-claude-rich")
        XCTAssertEqual(subagentHits.first?.agentId, "sub-1")

        let childMainHits = try db.searchMessages(query: "\"child agent slice\"")
        XCTAssertEqual(childMainHits.count, 1)
        XCTAssertEqual(childMainHits.first?.sessionId, "sess-child-agent")
        XCTAssertEqual(childMainHits.first?.agentId, "")
    }
}
