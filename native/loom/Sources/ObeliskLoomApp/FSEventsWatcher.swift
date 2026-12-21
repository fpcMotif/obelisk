// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#if os(macOS)
import CoreServices
import Foundation
import ObeliskLoomCore

final class FSEventsWatcher: @unchecked Sendable {
    private final class EventContext {
        weak var watcher: FSEventsWatcher?
    }

    private static let contextKey = DispatchSpecificKey<EventContext>()

    private let dispatcher: HostDispatcher
    private let requestedDirectories: [String]
    private let relevantTargets: [String]
    private let writerLockBasename: String
    private let latency: TimeInterval
    private let maxCoalesceDelay: TimeInterval
    private let queue = DispatchQueue(label: "com.obelisk.loom.fsevents", qos: .utility)
    private let lock = NSLock()

    private var stream: FSEventStreamRef?
    private var pendingFlush: DispatchWorkItem?
    private var burstStart: DispatchTime?
    private var started = false
    private var stopped = false
    private var revision: Int = 0
    private var subscribers: [UUID: @Sendable (Int) -> Void] = [:]

    init(
        dispatcher: HostDispatcher,
        directories: [String]? = nil,
        latency: TimeInterval = 0.15,
        maxCoalesceDelay: TimeInterval = 0.75
    ) {
        self.dispatcher = dispatcher
        let paths = dispatcher.paths
        let rawDirs = directories ?? [paths.dataDir, paths.configDir]
        self.requestedDirectories = Self.uniqueNonEmptyPaths(rawDirs)
        self.relevantTargets = Self.expandCanonicalVariants(self.requestedDirectories)
        self.writerLockBasename = (paths.writerLockPath as NSString).lastPathComponent
        self.latency = max(0.05, latency)
        self.maxCoalesceDelay = max(self.latency, maxCoalesceDelay)

        let context = EventContext()
        context.watcher = self
        queue.setSpecific(key: Self.contextKey, value: context)
    }

    deinit {
        pendingFlush?.cancel()
        pendingFlush = nil
        if let activeStream = stream {
            stream = nil
            FSEventStreamStop(activeStream)
            FSEventStreamInvalidate(activeStream)
            FSEventStreamRelease(activeStream)
        }
    }

    var currentRevision: Int {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    @discardableResult
    func subscribe(_ handler: @escaping @Sendable (Int) -> Void) -> () -> Void {
        let id = UUID()
        lock.lock()
        subscribers[id] = handler
        lock.unlock()
        return { [weak self] in
            self?.unsubscribe(id)
        }
    }

    private func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    func start() {
        lock.lock()
        if started || stopped {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        queue.async { [weak self] in
            self?.startStreamOnQueue()
        }
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        lock.unlock()

        if DispatchQueue.getSpecific(key: Self.contextKey) != nil {
            tearDownOnQueue()
        } else {
            queue.sync {
                self.tearDownOnQueue()
            }
        }
    }

    func checkNow() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isStopped = self.stopped
            self.lock.unlock()
            guard !isStopped else { return }
            self.flushPollOnQueue()
        }
    }

    private func startStreamOnQueue() {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped, stream == nil else { return }

        let watchRoots = Self.computeWatchRoots(for: requestedDirectories)
        guard !watchRoots.isEmpty else { return }

        let callback: FSEventStreamCallback = { _, _, numEvents, eventPaths, eventFlags, _ in
            guard let context = DispatchQueue.getSpecific(key: FSEventsWatcher.contextKey),
                  let watcher = context.watcher,
                  let paths = unsafeBitCast(eventPaths, to: CFArray.self) as? [String] else {
                return
            }
            let forceRescan = UnsafeBufferPointer(start: eventFlags, count: numEvents).contains { flag in
                let mask = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                )
                return (flag & mask) != 0
            }
            watcher.handleFSEventsOnQueue(paths: paths, forceRescan: forceRescan)
        }

        let flags = kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagWatchRoot

        if let created = FSEventStreamCreate(
            nil,
            callback,
            nil,
            watchRoots as CFArray,
            UInt64(kFSEventStreamEventIdSinceNow),
            CFTimeInterval(latency),
            FSEventStreamCreateFlags(flags)
        ) {
            FSEventStreamSetDispatchQueue(created, queue)
            if FSEventStreamStart(created) {
                stream = created
            } else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
            }
        }
    }

    private func tearDownOnQueue() {
        pendingFlush?.cancel()
        pendingFlush = nil
        burstStart = nil
        if let activeStream = stream {
            stream = nil
            FSEventStreamStop(activeStream)
            FSEventStreamInvalidate(activeStream)
            FSEventStreamRelease(activeStream)
        }
    }

    private func handleFSEventsOnQueue(paths: [String], forceRescan: Bool) {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }

        if !forceRescan && !paths.contains(where: { isRelevantEventPath($0) }) {
            return
        }

        let now = DispatchTime.now()
        if burstStart == nil {
            burstStart = now
        }

        let elapsedSeconds: Double
        if let start = burstStart {
            elapsedSeconds = Double(now.uptimeNanoseconds &- start.uptimeNanoseconds) / 1_000_000_000.0
        } else {
            elapsedSeconds = 0
        }

        if elapsedSeconds >= maxCoalesceDelay {
            flushPollOnQueue()
            return
        }

        pendingFlush?.cancel()
        let remainingCap = max(0.02, min(latency, maxCoalesceDelay - elapsedSeconds))
        let work = DispatchWorkItem { [weak self] in
            self?.flushPollOnQueue()
        }
        pendingFlush = work
        queue.asyncAfter(deadline: .now() + remainingCap, execute: work)
    }

    private func flushPollOnQueue() {
        pendingFlush?.cancel()
        pendingFlush = nil
        burstStart = nil

        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }

        guard dispatcher.pollFilesystemChange() else { return }

        let nextRevision: Int
        let activeSubscribers: [@Sendable (Int) -> Void]
        lock.lock()
        revision += 1
        nextRevision = revision
        activeSubscribers = Array(subscribers.values)
        lock.unlock()

        for notify in activeSubscribers {
            notify(nextRevision)
        }
    }

    private func isRelevantEventPath(_ rawPath: String) -> Bool {
        let cleaned = Self.trimTrailingSlash(URL(fileURLWithPath: rawPath).standardizedFileURL.path)
        let lastComponent = (cleaned as NSString).lastPathComponent
        if !writerLockBasename.isEmpty && lastComponent.hasPrefix(writerLockBasename) {
            return false
        }
        for target in relevantTargets {
            if cleaned == target { return true }
            if cleaned.hasPrefix(target + "/") { return true }
            if target.hasPrefix(cleaned + "/") { return true }
        }
        return false
    }

    // MARK: - Watch Root & Symlink Resolution Helpers

    private static func computeWatchRoots(for requested: [String]) -> [String] {
        let fm = FileManager.default
        var roots: [String] = []
        var seen = Set<String>()

        func appendIfUnique(_ path: String) {
            let trimmed = trimTrailingSlash(path)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            roots.append(trimmed)
        }

        for dir in requested {
            let canonical = resolveSymlinksPreservingMissingTail(dir)
            if fm.fileExists(atPath: canonical) {
                appendIfUnique(canonical)
            } else {
                appendIfUnique(canonical)
                if let existingAncestor = nearestExistingAncestor(of: canonical, fileManager: fm) {
                    appendIfUnique(existingAncestor)
                }
            }
        }
        return roots
    }

    private static func nearestExistingAncestor(of path: String, fileManager: FileManager) -> String? {
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty {
            if fileManager.fileExists(atPath: current) {
                return URL(fileURLWithPath: current).resolvingSymlinksInPath().path
            }
            if current == "/" { break }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        return nil
    }

    private static func expandCanonicalVariants(_ paths: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for path in paths {
            let standardized = trimTrailingSlash(URL(fileURLWithPath: path).standardizedFileURL.path)
            if !standardized.isEmpty && seen.insert(standardized).inserted {
                out.append(standardized)
            }
            let resolved = trimTrailingSlash(resolveSymlinksPreservingMissingTail(path))
            if !resolved.isEmpty && seen.insert(resolved).inserted {
                out.append(resolved)
            }
        }
        return out
    }

    private static func resolveSymlinksPreservingMissingTail(_ rawPath: String) -> String {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: rawPath).standardizedFileURL
        var tail: [String] = []

        while !fm.fileExists(atPath: current.path) && current.path != "/" {
            let last = current.lastPathComponent
            if last.isEmpty || last == "/" { break }
            tail.append(last)
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }

        var resolved = current.resolvingSymlinksInPath()
        for component in tail.reversed() {
            resolved.appendPathComponent(component, isDirectory: false)
        }
        return resolved.standardizedFileURL.path
    }

    private static func uniqueNonEmptyPaths(_ rawPaths: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawPaths {
            let trimmed = trimTrailingSlash(raw)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        guard path.count > 1 && path.hasSuffix("/") else { return path }
        var copy = path
        while copy.count > 1 && copy.hasSuffix("/") {
            copy.removeLast()
        }
        return copy
    }
}
#endif
