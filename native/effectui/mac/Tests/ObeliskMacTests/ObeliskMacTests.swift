// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#if os(macOS)
import AppKit
import Darwin
import EffectSwiftUI
import Foundation
import ObeliskSQLiteCore
import SQLite3
import SwiftUI
import XCTest
@testable import ObeliskMac

@MainActor
final class ObeliskMacTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "obelisk-mac-test-") throws -> String {
        let baseTmp = ObeliskPaths.posixRealpath("/tmp") ?? "/tmp"
        let rawPath = ObeliskPaths.joinPosixPath(baseTmp, "\(prefix)\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: rawPath, withIntermediateDirectories: true)
        return ObeliskPaths.posixRealpath(rawPath) ?? rawPath
    }

    private static func currentPhysicalFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    private func seedLiveWalFixture(at dbPath: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "ObeliskMacTests", code: 10, userInfo: [NSLocalizedDescriptionKey: "Failed to open fixture DB"])
        }
        defer { sqlite3_close_v2(db) }

        var repoRootURL = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            repoRootURL.deleteLastPathComponent()
        }
        let schemaURL = repoRootURL.appendingPathComponent("packages/core/src/schema.sql")
        let schemaSQL = try String(contentsOf: schemaURL, encoding: .utf8)

        let seedSQL = """
        PRAGMA journal_mode = WAL;
        \(schemaSQL)
        ALTER TABLE memories ADD COLUMN body TEXT;
        ALTER TABLE memories ADD COLUMN updated_at TEXT;
        INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source)
        VALUES ('claude:s1', 'Stage 1 SwiftUI Cold Launch Probe', 'obelisk', '/tmp/obelisk', '2026-12-17T01:00:00Z', '2026-12-17T01:05:00Z', 'effectui', '1.0', 2, '/tmp/s1.jsonl', 'claude');
        INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, is_meta, visibility, source)
        VALUES ('m1', 'claude:s1', 'user', '2026-12-17T01:00:01Z', 'user', 'Measure cold launch latency and Mach phys_footprint', 'text', 0, 'visible', 'claude');
        INSERT INTO memories (id, session_id, project, path, summary, body, created_at, updated_at, deleted_at)
        VALUES ('mem-1', 'claude:s1', 'obelisk', '/tmp/obelisk/.obelisk/memories/stage1.md', 'Stage 1 native memory budget', '# Native Memory Budget\nKeep idle dirty footprint minimal.', '2026-12-17T01:06:00Z', '2026-12-17T01:06:00Z', NULL);
        """
        guard sqlite3_exec(db, seedSQL, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "ObeliskMacTests", code: 11, userInfo: [NSLocalizedDescriptionKey: "Failed to seed SQL: \(msg)"])
        }
    }

    private func appendSessionToLiveWal(at dbPath: String, sessionId: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            throw NSError(domain: "ObeliskMacTests", code: 12, userInfo: [NSLocalizedDescriptionKey: "Failed to reopen WAL DB"])
        }
        defer { sqlite3_close_v2(db) }
        let sql = """
        PRAGMA busy_timeout = 250;
        INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, git_branch, version, message_count, jsonl_path, source)
        VALUES ('\(sessionId)', 'Live FSEvents Appended Session', 'obelisk', '/tmp/obelisk', '2026-12-17T02:00:00Z', '2026-12-17T02:01:00Z', 'effectui', '1.0', 1, '/tmp/s2.jsonl', 'codex');
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw NSError(domain: "ObeliskMacTests", code: 13, userInfo: [NSLocalizedDescriptionKey: "Failed to append session: \(msg)"])
        }
    }

    func testBundledWindowConfigurationAndJsBundleLookup() throws {
        let windowConfig = try ObeliskMacResources.loadWindowConfiguration()
        XCTAssertEqual(windowConfig.id, "obelisk-main")
        XCTAssertEqual(windowConfig.title, "Obelisk")
        XCTAssertEqual(windowConfig.width, 1180)
        XCTAssertEqual(windowConfig.height, 760)
        XCTAssertEqual(windowConfig.minWidth, 860)
        XCTAssertEqual(windowConfig.minHeight, 540)

        let (script, byteCount) = try ObeliskMacResources.loadBundleScript()
        XCTAssertGreaterThan(byteCount, 0)
        XCTAssertFalse(script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testNativeServicesRegistersAllTwelveCanonicalChannels() throws {
        let tempDir = try makeTempDirectory(prefix: "obelisk-mac-services-")
        defer { try? FileManager.default.removeItem(atPath: tempDir) }
        let paths = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": tempDir],
            homeDir: tempDir
        )
        let actor = ObeliskSQLiteActor(paths: paths)
        let watcher = FSEventsWatcher(paths: paths)
        defer { watcher.stop() }

        var revealedURLs: [[URL]] = []
        var openedEditorURLs: [URL] = []

        let services = ObeliskNativeServices.makeAll(
            sqliteActor: actor,
            watcher: watcher,
            env: ["OBELISK_HOME": tempDir],
            homeDir: tempDir,
            activateFinderViewer: { urls in
                revealedURLs.append(urls)
            },
            openEditorURL: { url in
                openedEditorURLs.append(url)
                return true
            }
        )

        XCTAssertEqual(services.count, 12)
        XCTAssertEqual(services.map(\.name), ObeliskServiceNames.all)
        XCTAssertEqual(Set(services.map(\.name)).count, 12)
        XCTAssertTrue(revealedURLs.isEmpty)
        XCTAssertTrue(openedEditorURLs.isEmpty)
    }

    func testFSEventsWatcherWakesSuspendedWaiterOnLiveDatabaseWrite() async throws {
        let tempDir = try makeTempDirectory(prefix: "obelisk-mac-fsevents-")
        defer { try? FileManager.default.removeItem(atPath: tempDir) }
        let paths = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": tempDir],
            homeDir: tempDir
        )
        let watcher = FSEventsWatcher(paths: paths, debounceMilliseconds: 30)
        watcher.start()
        defer { watcher.stop() }

        XCTAssertEqual(watcher.revision, 0)

        let waiterTask = Task { @MainActor in
            try await watcher.wait(sinceRevision: 0)
        }

        // Allow FSEvents stream registration to settle before writing to `obelisk.sqlite`.
        try await Task.sleep(nanoseconds: 60_000_000)
        try Data("sqlite-wal-change-probe".utf8)
            .write(to: URL(fileURLWithPath: paths.dbPath), options: .atomic)

        // Race against a 5-second timeout so any regression fails fast instead of hanging CI.
        let change = try await withThrowingTaskGroup(of: DatabaseChangeResult.self) { group in
            group.addTask {
                try await waiterTask.value
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                throw NSError(
                    domain: "ObeliskMacTests",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for FSEventsWatcher wakeup"]
                )
            }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return first
        }

        XCTAssertGreaterThanOrEqual(change.revision, 1)

        // Immediate return when `sinceRevision < watcher.revision`.
        let immediate = try await watcher.wait(sinceRevision: 0)
        XCTAssertEqual(immediate.revision, watcher.revision)

        // Cancellation cleans up pending continuation cleanly (use a quiet directory
        // so trailing APFS `.atomic` rename events from the write above cannot race).
        let idleDir = try makeTempDirectory(prefix: "obelisk-mac-fsevents-cancel-")
        defer { try? FileManager.default.removeItem(atPath: idleDir) }
        let idlePaths = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": idleDir],
            homeDir: idleDir
        )
        let idleWatcher = FSEventsWatcher(paths: idlePaths, debounceMilliseconds: 30)
        defer { idleWatcher.stop() }
        let cancelledTask = Task { @MainActor in
            try await idleWatcher.wait(sinceRevision: 0)
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            XCTFail("Expected cancelled waiter to throw CancellationError")
        } catch is CancellationError {
            // Expected clean cancellation.
        }
    }

    func testEndToEndSwiftUISurfaceMountsAppBundleQueriesWALAndRefreshesViaFSEvents() async throws {
        let tempDir = try makeTempDirectory(prefix: "obelisk-mac-e2e-")
        defer { try? FileManager.default.removeItem(atPath: tempDir) }
        let paths = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": tempDir],
            homeDir: tempDir
        )
        try seedLiveWalFixture(at: paths.dbPath)

        let t0 = DispatchTime.now().uptimeNanoseconds
        let (script, bundleBytes) = try ObeliskMacResources.loadBundleScript()
        let actor = ObeliskSQLiteActor(paths: paths)
        let watcher = FSEventsWatcher(paths: paths, debounceMilliseconds: 30)
        watcher.start()
        defer { watcher.stop() }

        var callCounts: [String: Int] = [:]
        let services = ObeliskNativeServices.makeAll(
            sqliteActor: actor,
            watcher: watcher,
            env: ["OBELISK_HOME": tempDir],
            homeDir: tempDir,
            onServiceCall: { name in
                callCounts[name, default: 0] += 1
            }
        )

        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let hostingView = NSHostingView(
            rootView: EffectSwiftUISurface(script: script, services: services)
        )
        window.contentView = hostingView
        window.orderFront(nil)
        defer { window.close() }

        let mountDeadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < mountDeadline {
            let ready = (callCounts[ObeliskServiceNames.getBootstrap] ?? 0) >= 1
                && (callCounts[ObeliskServiceNames.queryFacets] ?? 0) >= 1
                && (callCounts[ObeliskServiceNames.queryCatalogue] ?? 0) >= 1
                && (callCounts[ObeliskServiceNames.waitDatabaseChange] ?? 0) >= 1
            if ready { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        hostingView.layoutSubtreeIfNeeded()
        let coldMountMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        let activeFootprintMB = Self.currentPhysicalFootprintMB()

        XCTAssertGreaterThanOrEqual(callCounts[ObeliskServiceNames.getBootstrap] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(callCounts[ObeliskServiceNames.queryFacets] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(callCounts[ObeliskServiceNames.queryCatalogue] ?? 0, 1)
        XCTAssertGreaterThanOrEqual(callCounts[ObeliskServiceNames.waitDatabaseChange] ?? 0, 1)

        let catalogueCallsBeforeWrite = callCounts[ObeliskServiceNames.queryCatalogue] ?? 0

        // Write a new session directly into the SQLite WAL file and verify real
        // FSEvents wakes JavaScriptCore -> Reactivity.invalidate -> QueryCatalogue!
        try await Task.sleep(for: .milliseconds(60))
        try appendSessionToLiveWal(at: paths.dbPath, sessionId: "codex:s2")

        let refreshDeadline = ContinuousClock.now + .seconds(5)
        while (callCounts[ObeliskServiceNames.queryCatalogue] ?? 0) <= catalogueCallsBeforeWrite,
              ContinuousClock.now < refreshDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertGreaterThan(
            callCounts[ObeliskServiceNames.queryCatalogue] ?? 0,
            catalogueCallsBeforeWrite,
            "Expected live WAL write to wake FSEvents -> Obelisk.WaitDatabaseChange -> Reactivity refetch of Obelisk.QueryCatalogue"
        )

        let updatedCatalogue = try await actor.queryCatalogue(
            CatalogueInput(query: "", source: "all", project: "all", quiet: false, limit: 60, offset: 0)
        )
        XCTAssertEqual(updatedCatalogue.sessions.map(\.id), ["codex:s2", "claude:s1"])

        await actor.releaseMemory()
        let postReleaseFootprintMB = Self.currentPhysicalFootprintMB()
        print(
            "[ObeliskMacBenchmark] bundle_bytes=\(bundleBytes) cold_mount_ms=\(String(format: "%.2f", coldMountMs)) " +
            "phys_footprint_active_mb=\(String(format: "%.2f", activeFootprintMB)) " +
            "phys_footprint_idle_mb=\(String(format: "%.2f", postReleaseFootprintMB))"
        )
    }
}
#endif
