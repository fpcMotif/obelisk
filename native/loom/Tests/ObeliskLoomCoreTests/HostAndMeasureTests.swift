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

final class HostAndMeasureTests: XCTestCase {
    func testLibraryManifestMatchesHostDispatcherFunctionSpecsOneForOne() throws {
        let manifestURL = SeededDatabaseFixture.repositoryRootURL()
            .appendingPathComponent("native")
            .appendingPathComponent("loom")
            .appendingPathComponent("Sources")
            .appendingPathComponent("ObeliskLoomApp")
            .appendingPathComponent("Loom")
            .appendingPathComponent("obelisk.library.json")

        let data = try Data(contentsOf: manifestURL)
        let fileManifest = try JSONDecoder().decode(HostLibraryManifest.self, from: data)
        let swiftManifest = HostDispatcher.libraryManifest

        XCTAssertEqual(fileManifest.name, "obelisk")
        XCTAssertEqual(fileManifest.functions.count, 14)
        XCTAssertEqual(
            fileManifest,
            swiftManifest,
            "obelisk.library.json must match HostDispatcher.libraryManifest 1-for-1"
        )
    }

    func testHostDispatcherConsistentBridgeRecordShapesAcrossAllEndpoints() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-dispatcher-shapes")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let dispatcher = HostDispatcher(dbPath: corpus.dbPath)

        func assertHomogeneousRecordKeys(_ listValue: BridgeValue?, label: String) throws {
            let rows = try XCTUnwrap(listValue?.asList, "Expected list for \(label)")
            guard let firstKeys = rows.first?.asRecord.map({ Set($0.keys) }) else {
                return
            }
            XCTAssertFalse(firstKeys.isEmpty, "\(label) record keys should not be empty")
            for (idx, row) in rows.enumerated() {
                let keys = try XCTUnwrap(row.asRecord.map { Set($0.keys) }, "\(label)[\(idx)] is not a record")
                XCTAssertEqual(
                    keys,
                    firstKeys,
                    "\(label)[\(idx)] has inconsistent record key set — breaks Loom shape inline cache!"
                )
            }
        }

        let initial = try dispatcher.buildInitialState()
        XCTAssertEqual(initial["initialized"]?.asBool, true)
        try assertHomogeneousRecordKeys(initial["projects"], label: "initial.projects")
        try assertHomogeneousRecordKeys(initial["sessions"], label: "initial.sessions")
        try assertHomogeneousRecordKeys(initial["quietList"], label: "initial.quietList")

        let catalogue = try dispatcher.invoke("obelisk.searchCatalogue", args: [.string("all"), .string("all"), .string("")])
        try assertHomogeneousRecordKeys(catalogue["sessions"], label: "catalogue.sessions")

        let hits = try dispatcher.invoke("obelisk.searchMessages", args: [.string("writer-lease")])
        try assertHomogeneousRecordKeys(hits, label: "searchMessages")

        let detail = try dispatcher.invoke("obelisk.loadSession", args: [.string("sess-claude-rich")])
        XCTAssertEqual(detail["found"]?.asBool, true)
        try assertHomogeneousRecordKeys(detail["items"], label: "detail.items")
        try assertHomogeneousRecordKeys(detail["summaries"], label: "detail.summaries")

        // Verify not-found session payload has the exact same top-level key set as a found session!
        let missingDetail = try dispatcher.invoke("obelisk.loadSession", args: [.string("does-not-exist")])
        XCTAssertEqual(missingDetail["found"]?.asBool, false)
        XCTAssertEqual(
            Set(detail.asRecord?.keys.map { $0 } ?? []),
            Set(missingDetail.asRecord?.keys.map { $0 } ?? [])
        )

        let subDetail = try dispatcher.invoke(
            "obelisk.loadSubagent",
            args: [.string("sess-claude-rich"), .string("sub-1")]
        )
        XCTAssertEqual(subDetail["found"]?.asBool, true)
        XCTAssertEqual(subDetail["isSubagent"]?.asBool, true)
        XCTAssertEqual(
            Set(detail.asRecord?.keys.map { $0 } ?? []),
            Set(subDetail.asRecord?.keys.map { $0 } ?? [])
        )

        let memories = try dispatcher.invoke("obelisk.loadMemories", args: [.string("active")])
        try assertHomogeneousRecordKeys(memories["memories"], label: "memories")

        let memDetail = try dispatcher.invoke("obelisk.loadMemoryDetail", args: [.string("mem-alpha-active")])
        let missingMemDetail = try dispatcher.invoke("obelisk.loadMemoryDetail", args: [.string("missing-mem")])
        XCTAssertEqual(memDetail["found"]?.asBool, true)
        XCTAssertEqual(missingMemDetail["found"]?.asBool, false)
        XCTAssertEqual(
            Set(memDetail.asRecord?.keys.map { $0 } ?? []),
            Set(missingMemDetail.asRecord?.keys.map { $0 } ?? [])
        )

        let settings = try dispatcher.invoke("obelisk.loadSettings")
        try assertHomogeneousRecordKeys(settings["providers"], label: "settings.providers")
    }

    func testSpotlightMetadataNeverIndexDetectionAndCreation() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-spotlight")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let paths = ObeliskPaths.forExplicitDatabase(dbPath: corpus.dbPath, homeDir: corpus.homeDir.path)
        let dispatcher = HostDispatcher(paths: paths)

        // Initially `.metadata_never_index` is absent.
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.spotlightExclusionPath))
        let beforeSettings = try dispatcher.invoke("obelisk.loadSettings")
        XCTAssertEqual(beforeSettings["spotlightExcluded"]?.asBool, false)
        XCTAssertEqual(beforeSettings["spotlightMarkerPath"]?.asString, paths.spotlightExclusionPath)

        // Create `.metadata_never_index` via HostDispatcher.
        let createRes = try dispatcher.invoke("obelisk.createSpotlightExclusion")
        XCTAssertEqual(createRes["ok"]?.asBool, true)
        XCTAssertEqual(createRes["spotlightExcluded"]?.asBool, true)
        XCTAssertEqual(createRes["path"]?.asString, paths.spotlightExclusionPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.spotlightExclusionPath))

        let attrs = try FileManager.default.attributesOfItem(atPath: paths.spotlightExclusionPath)
        XCTAssertEqual(attrs[.size] as? UInt64, 0, "Expected 0-byte .metadata_never_index marker")

        // Settings immediately reflects active Spotlight exclusion.
        let afterSettings = try dispatcher.invoke("obelisk.loadSettings")
        XCTAssertEqual(afterSettings["spotlightExcluded"]?.asBool, true)
    }

    func testRebuildIndexExecutesMockObeliskCliViaObeliskBinAndReopensDatabase() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-rebuild-cli")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let paths = ObeliskPaths.forExplicitDatabase(dbPath: corpus.dbPath, homeDir: corpus.homeDir.path)

        // Pre-build a replacement SQLite DB that our mock `obelisk --build` script will move into place!
        let replacementSourceDb = tempDir.appendingPathComponent("prebuilt-replacement.sqlite").path
        do {
            let writer = try TestSQLiteWriter(path: replacementSourceDb)
            try writer.enableWAL()
            try writer.exec(try SeededDatabaseFixture.loadUpstreamSchemaSQL())
            try writer.run("""
            INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
            VALUES ('sess-from-mock-cli', 'Rebuilt By Mock OBELISK_BIN', 'alpha-app', ?, '2026-12-17T14:00:00.000Z', '2026-12-17T14:01:00.000Z', 'claude', 1);
            """, [.text(corpus.projectAlphaDir.path)])
            try writer.checkpointTruncate()
            writer.close()
        }

        // Write an executable mock `obelisk` CLI script verifying `--build` and atomically replacing OBELISK_HOME/obelisk.sqlite.
        let mockScriptURL = tempDir.appendingPathComponent("mock-obelisk")
        let scriptContent = """
        #!/bin/sh
        set -eu
        if [ "${1:-}" != "--build" ]; then
          echo '{"error":"expected --build flag"}'
          exit 2
        fi
        TARGET_DB="${OBELISK_HOME}/obelisk.sqlite"
        rm -f "${TARGET_DB}-wal" "${TARGET_DB}-shm"
        cp "\(replacementSourceDb)" "${TARGET_DB}.tmp"
        mv "${TARGET_DB}.tmp" "${TARGET_DB}"
        printf '{"ok":true,"db":"%s"}\\n' "${TARGET_DB}"
        """
        try scriptContent.write(to: mockScriptURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(chmod(mockScriptURL.path, 0o755), 0)

        let dispatcher = HostDispatcher(
            paths: paths,
            env: [
                "OBELISK_BIN": mockScriptURL.path,
                "OBELISK_HOME": paths.dataDir,
                "PATH": "/usr/bin:/bin",
            ]
        )

        let beforeBootstrap = try dispatcher.invoke("obelisk.bootstrap")
        XCTAssertEqual(beforeBootstrap["totalSessions"]?.asInt, 8)

        let rebuildRes = try dispatcher.invoke("obelisk.rebuildIndex")
        XCTAssertEqual(rebuildRes["ok"]?.asBool, true, "Mock rebuild failed: \(rebuildRes)")
        XCTAssertEqual(rebuildRes["exitCode"]?.asInt, 0)
        XCTAssertEqual(rebuildRes["dbPath"]?.asString, paths.dbPath)

        // Verify dispatcher automatically reopened the replaced database inode!
        let afterBootstrap = try dispatcher.invoke("obelisk.bootstrap")
        XCTAssertEqual(afterBootstrap["totalSessions"]?.asInt, 1)
        let loaded = try dispatcher.invoke("obelisk.loadSession", args: [.string("sess-from-mock-cli")])
        XCTAssertEqual(loaded["found"]?.asBool, true)
        XCTAssertEqual(loaded["title"]?.asString, "Rebuilt By Mock OBELISK_BIN")

        // Also test failing mock CLI (non-zero exit with JSON error) and missing binary handling.
        let failScriptURL = tempDir.appendingPathComponent("mock-obelisk-fail")
        try "#!/bin/sh\necho '{\"error\":\"writer lease held by another process\"}'\nexit 1\n"
            .write(to: failScriptURL, atomically: true, encoding: .utf8)
        XCTAssertEqual(chmod(failScriptURL.path, 0o755), 0)

        let failDispatcher = HostDispatcher(
            paths: paths,
            env: ["OBELISK_BIN": failScriptURL.path, "PATH": "/nonexistent"]
        )
        let failRes = try failDispatcher.invoke("obelisk.rebuildIndex")
        XCTAssertEqual(failRes["ok"]?.asBool, false)
        XCTAssertEqual(failRes["exitCode"]?.asInt, 1)
        XCTAssertEqual(failRes["message"]?.asString, "writer lease held by another process")

        let missingBinDispatcher = HostDispatcher(
            paths: ObeliskPaths.forExplicitDatabase(dbPath: paths.dbPath, homeDir: tempDir.path),
            env: ["OBELISK_BIN": tempDir.appendingPathComponent("no-such-bin").path, "PATH": "/nonexistent"]
        )
        // Only assert exitCode == -1 if no global /usr/local/bin/obelisk happens to be installed on host.
        if !FileManager.default.isExecutableFile(atPath: "/usr/local/bin/obelisk")
            && !FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/obelisk")
        {
            let noBinRes = try missingBinDispatcher.invoke("obelisk.rebuildIndex")
            XCTAssertEqual(noBinRes["ok"]?.asBool, false)
            XCTAssertEqual(noBinRes["exitCode"]?.asInt, -1)
        }
    }

    func testAllowlistedFileReferenceResolutionAcceptsInRootRegularFilesAndRejectsUntrustedEscapes() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-file-allowlist")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let paths = ObeliskPaths.forExplicitDatabase(dbPath: corpus.dbPath, homeDir: corpus.homeDir.path)

        // Configure `cursor` editor scheme in settings.json to verify editor URL construction too!
        try #"{"editorScheme":"cursor"}"#.write(
            to: URL(fileURLWithPath: paths.settingsPath),
            atomically: true,
            encoding: .utf8
        )

        let dispatcher = HostDispatcher(paths: paths)
        let expectedRealMain = try XCTUnwrap(SeededDatabaseFixture.realpathString(corpus.alphaMainSwiftFile.path))
        let expectedRealEditor = try XCTUnwrap(SeededDatabaseFixture.realpathString(corpus.alphaEditorTsFile.path))

        // 1. Accepts relative regular file inside session project_path / cwd with :line:column.
        let relResolved = try XCTUnwrap(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "src/main.swift:2:5"
            )
        )
        XCTAssertEqual(relResolved.filePath, expectedRealMain)
        XCTAssertEqual(relResolved.line, 2)
        XCTAssertEqual(relResolved.column, 5)
        XCTAssertEqual(relResolved.editorScheme, "cursor")
        XCTAssertEqual(relResolved.editorURLString, "cursor://file\(expectedRealMain):2:5")

        // 2. Accepts absolute regular file inside root with #L1C7 fragment.
        let absResolved = try XCTUnwrap(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "\(corpus.alphaEditorTsFile.path)#L1C7"
            )
        )
        XCTAssertEqual(absResolved.filePath, expectedRealEditor)
        XCTAssertEqual(absResolved.line, 1)
        XCTAssertEqual(absResolved.column, 7)

        // 3. Rejects path traversal (`../../etc/passwd` and `../../outside-secret.txt`).
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "../../../../etc/passwd"
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "../../outside-secret.txt"
            )
        )

        // 4. Rejects symlink inside project root whose realpath escapes outside the project root!
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "src/escape-link.txt"
            ),
            "Symlinks resolving outside session roots must be rejected after realpath check"
        )

        // 5. Rejects non-existent files, directories, files belonging to OTHER sessions' roots, and outside .app bundles!
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "src/does-not-exist.swift"
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "src/subdir"
            ),
            "Directories must never be opened as regular file references"
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: corpus.projectBetaDir.appendingPathComponent("pkg/worker.rs").path
            ),
            "Scoping is per-session, never corpus-wide"
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: corpus.outsideAppBundle.path
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: corpus.outsideAppBundle.appendingPathComponent("Contents/MacOS/Evil").path
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: "sess-claude-rich",
                memoryId: nil,
                rawTarget: "javascript:alert(1)"
            )
        )

        // 6. Memory markdown relative link resolution (`../../src/main.swift#L2` relative to `.obelisk/memories/mem-alpha-active.md`).
        let memResolved = try XCTUnwrap(
            dispatcher.resolveFileAction(
                sessionId: nil,
                memoryId: "mem-alpha-active",
                rawTarget: "../../src/main.swift#L2"
            )
        )
        XCTAssertEqual(memResolved.filePath, expectedRealMain)
        XCTAssertEqual(memResolved.line, 2)

        // Memory links reject absolute paths, traversal outside project root, and symlink escapes.
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: nil,
                memoryId: "mem-alpha-active",
                rawTarget: expectedRealMain
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: nil,
                memoryId: "mem-alpha-active",
                rawTarget: "../../../outside-secret.txt"
            )
        )
        XCTAssertNil(
            dispatcher.resolveFileAction(
                sessionId: nil,
                memoryId: "mem-alpha-active",
                rawTarget: "../../src/escape-link.txt"
            )
        )
    }

    func testMeasureRunnerReportsValidPositiveTimingsAndNonZeroResidentMemory() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-measure")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (corpus, _) = try SeededDatabaseFixture.createStandardCorpus(in: tempDir)
        let dispatcher = HostDispatcher(dbPath: corpus.dbPath)

        let report = try MeasureRunner.measure(dispatcher: dispatcher) { initialState in
            XCTAssertEqual(initialState["initialized"]?.asBool, true)
            XCTAssertEqual(initialState["totalSessions"]?.asInt, 8)
            return (compileMs: 1.25, firstFrameMs: 2.5)
        }

        XCTAssertTrue(report.dbInitialized)
        XCTAssertEqual(report.dbPath, corpus.dbPath)
        XCTAssertEqual(report.sessionCount, 8)
        XCTAssertEqual(report.memoryCount, 2)
        XCTAssertGreaterThan(report.dbOpenMs, 0.0)
        XCTAssertGreaterThan(report.initialQueryMs, 0.0)
        XCTAssertEqual(report.loomCompileMs, 1.25)
        XCTAssertEqual(report.firstFrameMs, 2.5)
        XCTAssertGreaterThan(report.launchToFirstFrameMs, 0.0)
        XCTAssertGreaterThan(report.residentMemoryBytes, 0)
        XCTAssertGreaterThan(report.residentMemoryMB, 0.0)
        XCTAssertGreaterThan(report.footprintBytes, 0)

        let jsonString = try report.toJSONString(prettyPrinted: true)
        let roundTripped = try JSONDecoder().decode(MeasureReport.self, from: Data(jsonString.utf8))
        XCTAssertEqual(roundTripped, report)
    }
}
