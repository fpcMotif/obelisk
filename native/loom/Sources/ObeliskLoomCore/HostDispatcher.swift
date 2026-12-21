// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
#endif

public enum HostDispatcherError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case unknownFunction(String)
    case missingArgument(function: String, parameter: String)

    public var description: String {
        switch self {
        case let .unknownFunction(name):
            return "Unknown Obelisk host library function: \(name)"
        case let .missingArgument(fn, param):
            return "Missing required parameter '\(param)' for \(fn)"
        }
    }

    public var errorDescription: String? {
        description
    }
}

public struct HostFunctionSpec: Sendable, Equatable, Codable {
    public let name: String
    public let parameters: [String]
    public let optional: Int
    public let kind: String
    public let access: String
    public let summary: String

    public var shortName: String {
        if name.hasPrefix("obelisk.") {
            return String(name.dropFirst("obelisk.".count))
        }
        return name
    }

    public init(
        name: String,
        parameters: [String],
        optional: Int = 0,
        kind: String,
        access: String = "app",
        summary: String
    ) {
        self.name = name
        self.parameters = parameters
        self.optional = optional
        self.kind = kind
        self.access = access
        self.summary = summary
    }
}

public struct HostLibraryManifest: Sendable, Equatable, Codable {
    public let name: String
    public let summary: String
    public let functions: [HostFunctionSpec]

    public init(name: String, summary: String, functions: [HostFunctionSpec]) {
        self.name = name
        self.summary = summary
        self.functions = functions
    }
}

/// Thread-safe host dispatcher bridging `.loom` `obelisk.*` calls to `ObeliskDatabase`.
public final class HostDispatcher: @unchecked Sendable {
    public static let librarySummary = "Obelisk read-only SQLite evidence index and macOS host bridge."

    public static let libraryFunctionSpecs: [HostFunctionSpec] = [
        HostFunctionSpec(
            name: "obelisk.bootstrap",
            parameters: [],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Load initial database status, statistics, sources, projects, and first session catalogue page."
        ),
        HostFunctionSpec(
            name: "obelisk.searchCatalogue",
            parameters: ["source", "project", "filterText", "limit", "offset"],
            optional: 2,
            kind: "async",
            access: "app",
            summary: "Query normal and quiet session catalogue rows filtered by source, project, and text substring."
        ),
        HostFunctionSpec(
            name: "obelisk.searchMessages",
            parameters: ["query", "source", "project", "limit"],
            optional: 3,
            kind: "async",
            access: "app",
            summary: "Run FTS5 full-text search across visible non-meta transcript messages."
        ),
        HostFunctionSpec(
            name: "obelisk.loadSession",
            parameters: ["sessionId"],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Load canonical assembled session detail timeline by session ID."
        ),
        HostFunctionSpec(
            name: "obelisk.loadSubagent",
            parameters: ["sessionId", "agentId"],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Load canonical assembled subagent conversation detail for a parent session and agent ID."
        ),
        HostFunctionSpec(
            name: "obelisk.loadMemories",
            parameters: ["view", "project", "query"],
            optional: 2,
            kind: "async",
            access: "app",
            summary: "Load active or archived durable memories filtered by project and search query."
        ),
        HostFunctionSpec(
            name: "obelisk.loadMemoryDetail",
            parameters: ["memoryId"],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Load a durable memory record with resolved markdown body, sync metadata, and anchors."
        ),
        HostFunctionSpec(
            name: "obelisk.loadSettings",
            parameters: [],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Load resolved storage paths, SQLite WAL statistics, Spotlight exclusion status, and provider diagnostics."
        ),
        HostFunctionSpec(
            name: "obelisk.rebuildIndex",
            parameters: [],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Invoke obelisk --build asynchronously off the main thread and refresh the read-only database handle."
        ),
        HostFunctionSpec(
            name: "obelisk.createSpotlightExclusion",
            parameters: [],
            optional: 0,
            kind: "async",
            access: "app",
            summary: "Create the .metadata_never_index Spotlight exclusion marker inside the Obelisk data directory."
        ),
        HostFunctionSpec(
            name: "obelisk.copyText",
            parameters: ["text"],
            optional: 0,
            kind: "action",
            access: "app",
            summary: "Copy plain text to the system pasteboard."
        ),
        HostFunctionSpec(
            name: "obelisk.revealPath",
            parameters: ["path"],
            optional: 0,
            kind: "action",
            access: "app",
            summary: "Reveal a local file or directory in Finder using NSWorkspace.activateFileViewerSelecting."
        ),
        HostFunctionSpec(
            name: "obelisk.openFileReference",
            parameters: ["sessionId", "memoryId", "rawTarget"],
            optional: 0,
            kind: "action",
            access: "app",
            summary: "Resolve an allowlisted regular file within session or memory roots and open via configured editor URL scheme."
        ),
        HostFunctionSpec(
            name: "obelisk.watchChanges",
            parameters: [],
            optional: 0,
            kind: "source",
            access: "app",
            summary: "Subscribe to coalesced FSEvents revisions for database, WAL, memories, and settings changes."
        ),
    ]

    public static var libraryManifest: HostLibraryManifest {
        HostLibraryManifest(
            name: "obelisk",
            summary: librarySummary,
            functions: libraryFunctionSpecs
        )
    }

    private struct FileFingerprint: Equatable {
        let exists: Bool
        let dev: UInt64
        let ino: UInt64
        let size: Int64
        let mtimeSec: Int64
        let mtimeNsec: Int64
    }

    private struct WatchSnapshot: Equatable {
        let db: FileFingerprint
        let wal: FileFingerprint
        let settings: FileFingerprint
        let spotlight: FileFingerprint
    }

    public let paths: ObeliskPaths
    private let env: [String: String]
    private let lock = NSLock()
    private let database: ObeliskDatabase
    private var lastSnapshot: WatchSnapshot

    public init(
        paths: ObeliskPaths,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.paths = paths
        self.env = env
        self.database = ObeliskDatabase(paths: paths)
        self.lastSnapshot = Self.captureSnapshot(for: paths)
    }

    public convenience init(
        dbPath: String,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.init(paths: ObeliskPaths.forExplicitDatabase(dbPath: dbPath), env: env)
    }

    internal func openDatabaseForMeasure() throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let opened = try database.openIfNeeded()
        lastSnapshot = Self.captureSnapshot(for: paths)
        return opened
    }

    public func buildInitialState() throws -> [String: BridgeValue] {
        let payload = try buildBootstrapData(initialLimit: 200)
        return [
            "initialized": .bool(payload.initialized),
            "dbPath": .string(paths.dbPath),
            "layout": .string(paths.layout.rawValue),
            "totalSessions": .int(payload.stats.totalSessions),
            "quietSessions": .int(payload.stats.quietSessions),
            "activeMemories": .int(payload.stats.activeMemories),
            "archivedMemories": .int(payload.stats.archivedMemories),
            "sources": .list(payload.sources.map { .string($0) }),
            "projects": .list(payload.projects.map { $0.toBridgeValue() }),
            "sessions": .list(payload.catalogue.sessions.map { $0.toBridgeValue() }),
            "quietList": .list(payload.catalogue.quietList.map { $0.toBridgeValue() }),
            "catalogueHasMore": .bool(payload.catalogue.hasMore),
        ]
    }

    public func pollFilesystemChange() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let reopened = (try? database.reopenIfReplaced()) ?? false
        let current = Self.captureSnapshot(for: paths)
        let changed = reopened || (current != lastSnapshot)
        lastSnapshot = current
        return changed
    }

    public func resolveFileAction(
        sessionId: String?,
        memoryId: String?,
        rawTarget: String
    ) -> ResolvedFileReference? {
        lock.lock()
        defer { lock.unlock() }
        _ = try? database.reopenIfReplaced()
        return try? database.resolveAllowlistedFileReference(
            sessionId: sessionId,
            memoryId: memoryId,
            rawTarget: rawTarget,
            env: env
        )
    }

    public func invoke(_ name: String, args: [BridgeValue] = []) throws -> BridgeValue {
        let shortName = name.hasPrefix("obelisk.")
            ? String(name.dropFirst("obelisk.".count))
            : name

        switch shortName {
        case "bootstrap":
            let data = try buildBootstrapData(initialLimit: 200)
            return .record([
                "initialized": .bool(data.initialized),
                "dbPath": .string(paths.dbPath),
                "layout": .string(paths.layout.rawValue),
                "totalSessions": .int(data.stats.totalSessions),
                "quietSessions": .int(data.stats.quietSessions),
                "activeMemories": .int(data.stats.activeMemories),
                "archivedMemories": .int(data.stats.archivedMemories),
                "sources": .list(data.sources.map { .string($0) }),
                "projects": .list(data.projects.map { $0.toBridgeValue() }),
                "sessions": .list(data.catalogue.sessions.map { $0.toBridgeValue() }),
                "quietList": .list(data.catalogue.quietList.map { $0.toBridgeValue() }),
                "hasMore": .bool(data.catalogue.hasMore),
            ])

        case "searchCatalogue":
            let source: String?
            let project: String?
            let filterText: String?
            let limit: Int
            let offset: Int
            if args.count == 1, let filterObj = args[0].asRecord {
                source = filterObj["source"]?.asString
                project = filterObj["project"]?.asString
                filterText = filterObj["filterText"]?.asString ?? filterObj["query"]?.asString
                limit = filterObj["limit"]?.asInt ?? 200
                offset = filterObj["offset"]?.asInt ?? 0
            } else {
                source = args.count > 0 ? args[0].asString : nil
                project = args.count > 1 ? args[1].asString : nil
                filterText = args.count > 2 ? args[2].asString : nil
                limit = (args.count > 3 ? args[3].asInt : nil) ?? 200
                offset = (args.count > 4 ? args[4].asInt : nil) ?? 0
            }
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            let res = try database.queryCatalogue(
                source: source,
                project: project,
                filterText: filterText,
                sortDesc: true,
                limit: limit,
                offset: offset
            )
            return res.toBridgeValue()

        case "searchMessages":
            let query = (args.count > 0 ? args[0].asString : nil) ?? ""
            let source = args.count > 1 ? args[1].asString : nil
            let project = args.count > 2 ? args[2].asString : nil
            let limit = (args.count > 3 ? args[3].asInt : nil) ?? 100
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            let hits = try database.searchMessages(
                query: query,
                source: source,
                project: project,
                limit: limit
            )
            return .list(hits.map { $0.toBridgeValue() })

        case "loadSession":
            guard let sessionId = args.first?.asString, !sessionId.isEmpty else {
                throw HostDispatcherError.missingArgument(function: "obelisk.loadSession", parameter: "sessionId")
            }
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            if let detail = try database.loadSessionDetail(sessionId: sessionId) {
                return detail.toBridgeValue()
            }
            return AssembledSessionDetail.notFoundPayload(id: sessionId)

        case "loadSubagent":
            let sessionId = (args.count > 0 ? args[0].asString : nil) ?? ""
            guard args.count > 1, let agentId = args[1].asString, !agentId.isEmpty else {
                throw HostDispatcherError.missingArgument(function: "obelisk.loadSubagent", parameter: "agentId")
            }
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            if let detail = try database.loadSubagentDetail(sessionId: sessionId, agentId: agentId) {
                return detail.toBridgeValue()
            }
            return AssembledSessionDetail.notFoundPayload(
                id: sessionId,
                isSubagent: true,
                parentSessionId: sessionId,
                agentId: agentId
            )

        case "loadMemories":
            let view = (args.count > 0 ? args[0].asString : nil) ?? "active"
            let project = args.count > 1 ? args[1].asString : nil
            let query = args.count > 2 ? args[2].asString : nil
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            return try database.queryMemories(view: view, project: project, query: query).toBridgeValue()

        case "loadMemoryDetail":
            guard let memoryId = args.first?.asString, !memoryId.isEmpty else {
                throw HostDispatcherError.missingArgument(function: "obelisk.loadMemoryDetail", parameter: "memoryId")
            }
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            if let record = try database.loadMemoryDetail(memoryId: memoryId) {
                return record.toDetailBridgeValue()
            }
            return MemoryRecord.notFoundDetailBridgeValue(id: memoryId)

        case "loadSettings":
            lock.lock()
            defer { lock.unlock() }
            _ = try database.reopenIfReplaced()
            return try database.loadSettingsSnapshot(env: env).toBridgeValue()

        case "rebuildIndex":
            return runRebuildIndexCommand()

        case "createSpotlightExclusion":
            return createSpotlightExclusionMarker()

        default:
            throw HostDispatcherError.unknownFunction(name)
        }
    }

    // MARK: - Internal Helpers

    private struct BootstrapBundle {
        let initialized: Bool
        let stats: ObeliskStats
        let sources: [String]
        let projects: [ProjectSummary]
        let catalogue: CatalogueResult
    }

    private func buildBootstrapData(initialLimit: Int) throws -> BootstrapBundle {
        lock.lock()
        defer { lock.unlock() }
        _ = try database.reopenIfReplaced()
        let initialized = try database.openIfNeeded()
        lastSnapshot = Self.captureSnapshot(for: paths)

        guard initialized else {
            return BootstrapBundle(
                initialized: false,
                stats: ObeliskStats(),
                sources: [],
                projects: [],
                catalogue: CatalogueResult(
                    totalCount: 0,
                    quietCount: 0,
                    hasMore: false,
                    sessions: [],
                    quietList: []
                )
            )
        }

        let stats = try database.queryStats()
        let sources = try database.querySources()
        let projects = try database.queryProjects()
        let catalogue = try database.queryCatalogue(limit: initialLimit, offset: 0)
        return BootstrapBundle(
            initialized: true,
            stats: stats,
            sources: sources,
            projects: projects,
            catalogue: catalogue
        )
    }

    private func createSpotlightExclusionMarker() -> BridgeValue {
        let markerPath = paths.spotlightExclusionPath
        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: paths.dataDir) {
                try fm.createDirectory(atPath: paths.dataDir, withIntermediateDirectories: true)
            }
            if !fm.fileExists(atPath: markerPath) {
                try Data().write(to: URL(fileURLWithPath: markerPath), options: .atomic)
            }
            let active = fm.fileExists(atPath: markerPath)
            lock.lock()
            lastSnapshot = Self.captureSnapshot(for: paths)
            lock.unlock()
            return .record([
                "ok": .bool(active),
                "spotlightExcluded": .bool(active),
                "path": .string(markerPath),
                "message": .string(active ? "Spotlight exclusion (.metadata_never_index) is active." : "Unable to verify Spotlight exclusion marker."),
            ])
        } catch {
            let active = FileManager.default.fileExists(atPath: markerPath)
            return .record([
                "ok": .bool(false),
                "spotlightExcluded": .bool(active),
                "path": .string(markerPath),
                "message": .string("Failed to create .metadata_never_index: \(error.localizedDescription)"),
            ])
        }
    }

    private func runRebuildIndexCommand() -> BridgeValue {
        guard let binPath = ObeliskPaths.resolveObeliskBinary(env: env, homeDir: paths.homeDir) else {
            return .record([
                "ok": .bool(false),
                "message": .string("Could not find 'obelisk' CLI executable in OBELISK_BIN, PATH, /opt/homebrew/bin, /usr/local/bin, or ~/.local/bin."),
                "dbPath": .string(paths.dbPath),
                "exitCode": .int(-1),
            ])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binPath)
        process.arguments = ["--build"]

        var childEnv = env
        if childEnv["OBELISK_HOME"] == nil && paths.layout == .custom {
            childEnv["OBELISK_HOME"] = paths.dataDir
        }
        process.environment = childEnv

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        do {
            try process.run()
        } catch {
            return .record([
                "ok": .bool(false),
                "message": .string("Failed to launch \(binPath) --build: \(error.localizedDescription)"),
                "dbPath": .string(paths.dbPath),
                "exitCode": .int(-1),
            ])
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        let exitCode = Int(process.terminationStatus)
        let stdoutText = String(decoding: outBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let stderrText = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        _ = try? database.reopenIfReplaced()
        _ = try? database.openIfNeeded()
        lastSnapshot = Self.captureSnapshot(for: paths)
        lock.unlock()

        if exitCode == 0 {
            var reportedDb = paths.dbPath
            if let parsed = BridgeValue.fromJSONString(stdoutText)?.asRecord,
               let dbStr = parsed["db"]?.asString, !dbStr.isEmpty
            {
                reportedDb = dbStr
            }
            return .record([
                "ok": .bool(true),
                "message": .string("Index rebuilt cleanly (\(reportedDb))."),
                "dbPath": .string(reportedDb),
                "exitCode": .int(0),
            ])
        } else {
            var errorMessage = stderrText.isEmpty ? stdoutText : stderrText
            if let parsed = BridgeValue.fromJSONString(stdoutText)?.asRecord,
               let errStr = parsed["error"]?.asString, !errStr.isEmpty
            {
                errorMessage = errStr
            }
            if errorMessage.isEmpty {
                errorMessage = "obelisk --build exited with status \(exitCode)"
            }
            return .record([
                "ok": .bool(false),
                "message": .string(errorMessage),
                "dbPath": .string(paths.dbPath),
                "exitCode": .int(exitCode),
            ])
        }
    }

    private static func captureSnapshot(for paths: ObeliskPaths) -> WatchSnapshot {
        WatchSnapshot(
            db: fingerprint(at: paths.dbPath),
            wal: fingerprint(at: "\(paths.dbPath)-wal"),
            settings: fingerprint(at: paths.settingsPath),
            spotlight: fingerprint(at: paths.spotlightExclusionPath)
        )
    }

    private static func fingerprint(at path: String) -> FileFingerprint {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return FileFingerprint(exists: false, dev: 0, ino: 0, size: 0, mtimeSec: 0, mtimeNsec: 0)
        }
        #if os(macOS)
        let mtimeSec = Int64(st.st_mtimespec.tv_sec)
        let mtimeNsec = Int64(st.st_mtimespec.tv_nsec)
        #else
        let mtimeSec = Int64(st.st_mtim.tv_sec)
        let mtimeNsec = Int64(st.st_mtim.tv_nsec)
        #endif
        return FileFingerprint(
            exists: true,
            dev: UInt64(truncatingIfNeeded: st.st_dev),
            ino: UInt64(truncatingIfNeeded: st.st_ino),
            size: Int64(st.st_size),
            mtimeSec: mtimeSec,
            mtimeNsec: mtimeNsec
        )
    }
}
