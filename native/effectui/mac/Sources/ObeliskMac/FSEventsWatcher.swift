// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#if os(macOS)
import CoreServices
import Foundation
import ObeliskSQLiteCore

/// Top-level `nonisolated` callback target and `@convention(c)` functions so
/// Swift 6 (SE-0423) never synthesizes a `@MainActor` runtime isolation check
/// when `CoreServices` invokes `FSEvents` callbacks on `watcherQueue`.
private final class FSEventsCallbackBox: Sendable {
    let watchedTargets: Set<String>
    let watchedDirs: Set<String>
    let notifyMatch: @Sendable () -> Void

    init(
        watchedTargets: Set<String>,
        watchedDirs: Set<String>,
        notifyMatch: @escaping @Sendable () -> Void
    ) {
        self.watchedTargets = watchedTargets
        self.watchedDirs = watchedDirs
        self.notifyMatch = notifyMatch
    }

    func handleEvents(paths: [String], flags: UnsafePointer<FSEventStreamEventFlags>, count: Int) {
        let forceMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMustScanSubDirs
        )
        for idx in 0..<count {
            guard idx < paths.count else { continue }
            let rawPath = paths[idx]
            let normalized = ObeliskPaths.normalizePosixPath(rawPath)
            if (flags[idx] & forceMask) != 0 && overlapsWatchedDirectory(normalized) {
                notifyMatch()
                return
            }
            if matchesWatchedFile(normalized) {
                notifyMatch()
                return
            }
        }
    }

    private func overlapsWatchedDirectory(_ normalized: String) -> Bool {
        for dir in watchedDirs {
            if normalized == dir
                || normalized.hasPrefix(dir + "/")
                || dir.hasPrefix(normalized + "/")
                || normalized == "/" {
                return true
            }
        }
        return false
    }

    private func matchesWatchedFile(_ normalized: String) -> Bool {
        if watchedDirs.contains(normalized) || watchedTargets.contains(normalized) {
            return true
        }
        let dir = (normalized as NSString).deletingLastPathComponent
        guard watchedDirs.contains(dir) else { return false }
        let base = (normalized as NSString).lastPathComponent
        if base == "obelisk.sqlite"
            || base == "obelisk.sqlite-wal"
            || base == "settings.json" {
            return true
        }
        return false
    }
}

private func fsEventsContextRelease(_ ptr: UnsafeRawPointer?) {
    guard let ptr else { return }
    Unmanaged<FSEventsCallbackBox>.fromOpaque(ptr).release()
}

private func fsEventsStreamCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ clientCallBackInfo: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    _ = streamRef
    _ = eventIds
    guard let clientCallBackInfo else { return }
    let box = Unmanaged<FSEventsCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    let cfPaths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
    box.handleEvents(paths: cfPaths, flags: eventFlags, count: numEvents)
}

/// Zero-polling macOS `FSEvents` watcher monitoring `obelisk.sqlite`,
/// `obelisk.sqlite-wal`, and `settings.json` with a 75 ms debounce and
/// cancellable `CheckedContinuation` revision waiters (`0.0%` idle CPU).
@MainActor
public final class FSEventsWatcher {
    public private(set) var revision: Int = 0

    private let paths: ObeliskResolvedPaths
    private let debounceNanoseconds: UInt64
    private let onRevisionChanged: (@MainActor (Int) -> Void)?
    private let watcherQueue = DispatchQueue(
        label: "com.obelisk.effectui.fsevents",
        qos: .utility
    )

    private var stream: FSEventStreamRef?
    private var watchingFallbackAncestor: Bool = false
    private var debounceTask: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<DatabaseChangeResult, Error>] = [:]

    public init(
        paths: ObeliskResolvedPaths,
        debounceMilliseconds: UInt64 = 75,
        onRevisionChanged: (@MainActor (Int) -> Void)? = nil
    ) {
        self.paths = paths
        self.debounceNanoseconds = debounceMilliseconds * 1_000_000
        self.onRevisionChanged = onRevisionChanged
    }

    /// Starts the `FSEvents` kernel stream. Safe to call multiple times.
    public func start() {
        guard stream == nil else { return }

        let canonicalDataDir = Self.canonicalizePossiblyNonexistentPath(paths.dataDir)
        let canonicalConfigDir = Self.canonicalizePossiblyNonexistentPath(paths.configDir)

        let watchedDirs: Set<String> = [
            paths.dataDir,
            canonicalDataDir,
            paths.configDir,
            canonicalConfigDir,
        ]

        var watchedTargets = Set<String>()
        for dataRoot in [paths.dataDir, canonicalDataDir] {
            watchedTargets.insert(ObeliskPaths.joinPosixPath(dataRoot, "obelisk.sqlite"))
            watchedTargets.insert(ObeliskPaths.joinPosixPath(dataRoot, "obelisk.sqlite-wal"))
        }
        for configRoot in [paths.configDir, canonicalConfigDir] {
            watchedTargets.insert(ObeliskPaths.joinPosixPath(configRoot, "settings.json"))
        }

        // Watch the nearest existing ancestor directory when `dataDir` / `configDir`
        // does not exist yet (e.g. fresh install prior to first `obelisk --build`),
        // then narrow the stream as soon as the target directory is created.
        var streamRoots: [String] = []
        var usedAncestor = false
        for candidate in [canonicalDataDir, canonicalConfigDir] {
            let existing = Self.nearestExistingDirectory(for: candidate)
            if existing != candidate {
                usedAncestor = true
            }
            if !streamRoots.contains(existing) {
                streamRoots.append(existing)
            }
        }
        guard !streamRoots.isEmpty else { return }
        watchingFallbackAncestor = usedAncestor

        let target = FSEventsCallbackBox(
            watchedTargets: watchedTargets,
            watchedDirs: watchedDirs,
            notifyMatch: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleDebouncedBump()
                }
            }
        )

        let retainedInfo = Unmanaged.passRetained(target).toOpaque()
        var context = FSEventStreamContext(
            version: 0,
            info: retainedInfo,
            retain: nil,
            release: fsEventsContextRelease,
            copyDescription: nil
        )

        let createFlags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer
        )

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            fsEventsStreamCallback,
            &context,
            streamRoots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            createFlags
        ) else {
            Unmanaged<FSEventsCallbackBox>.fromOpaque(retainedInfo).release()
            return
        }

        FSEventStreamSetDispatchQueue(created, watcherQueue)
        if FSEventStreamStart(created) {
            stream = created
        } else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
        }
    }

    private func teardownStreamOnly() {
        if let activeStream = stream {
            stream = nil
            watchingFallbackAncestor = false
            FSEventStreamStop(activeStream)
            FSEventStreamInvalidate(activeStream)
            FSEventStreamRelease(activeStream)
        }
    }

    /// Stops the `FSEvents` stream and cancels any suspended waiters cleanly.
    public func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        teardownStreamOnly()

        let pending = waiters
        waiters.removeAll()
        for continuation in pending.values {
            continuation.resume(throwing: CancellationError())
        }
    }

    /// Manually bumps the revision and wakes all pending waiters (used after
    /// `Obelisk.RunBuild` completes or in deterministic unit tests).
    public func bumpRevision() {
        debounceTask?.cancel()
        debounceTask = nil
        commitBump()
    }

    /// Suspends until `revision > sinceRevision`, cancelling cleanly when the
    /// caller's Swift `Task` or `EffectSwiftUI` fiber is interrupted.
    public func wait(sinceRevision: Int) async throws -> DatabaseChangeResult {
        try Task.checkCancellation()
        if sinceRevision < revision {
            return DatabaseChangeResult(revision: revision)
        }

        let waiterId = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if sinceRevision < self.revision {
                    continuation.resume(returning: DatabaseChangeResult(revision: self.revision))
                } else {
                    self.waiters[waiterId] = continuation
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: waiterId)?.resume(throwing: CancellationError())
            }
        }
    }

    private func scheduleDebouncedBump() {
        debounceTask?.cancel()
        let delayNs = debounceNanoseconds
        debounceTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled else { return }
            self?.commitBump()
        }
    }

    private func commitBump() {
        debounceTask = nil
        if watchingFallbackAncestor
            && (ObeliskPaths.isDirectory(paths.dataDir) || ObeliskPaths.isDirectory(paths.configDir)) {
            teardownStreamOnly()
            start()
        }
        revision += 1
        let nextRevision = revision
        onRevisionChanged?(nextRevision)

        let pending = waiters
        waiters.removeAll()
        let payload = DatabaseChangeResult(revision: nextRevision)
        for continuation in pending.values {
            continuation.resume(returning: payload)
        }
    }

    private static func nearestExistingDirectory(for targetDir: String) -> String {
        var current = ObeliskPaths.normalizePosixPath(targetDir)
        while !current.isEmpty {
            if ObeliskPaths.isDirectory(current) {
                return ObeliskPaths.posixRealpath(current) ?? current
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return "/"
    }

    private static func canonicalizePossiblyNonexistentPath(_ rawPath: String) -> String {
        var current = ObeliskPaths.normalizePosixPath(rawPath)
        var tail: [String] = []
        while !current.isEmpty {
            if let real = ObeliskPaths.posixRealpath(current) {
                if tail.isEmpty {
                    return real
                }
                var rebuilt = real
                for part in tail.reversed() {
                    rebuilt = ObeliskPaths.joinPosixPath(rebuilt, part)
                }
                return rebuilt
            }
            let base = (current as NSString).lastPathComponent
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            if !base.isEmpty && base != "/" {
                tail.append(base)
            }
            current = parent
        }
        return ObeliskPaths.normalizePosixPath(rawPath)
    }
}
#endif
