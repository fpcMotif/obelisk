// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#if os(macOS)
import AppKit
import EffectSwiftUI
import Foundation
import ObeliskSQLiteCore
import SwiftUI

public enum ObeliskMacResourceError: Error, LocalizedError, Sendable {
    case missingResource(String)

    public var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            return "Missing required ObeliskMac bundle resource: \(name)"
        }
    }
}

/// Locates `App.window.json` and `App.jsbundle` across packaged `.app` bundles
/// (`Contents/Resources`) and SwiftPM (`Bundle.module` during `swift run` / `swift test`).
public enum ObeliskMacResources {
    private static let resourceBundleName = "ObeliskEffectUIMac_ObeliskMac.bundle"

    public static func locateResource(name: String, ext: String) -> URL? {
        // 1. Direct lookup in `Bundle.main` (`ObeliskMac.app/Contents/Resources/...`)
        //    so relocated `.app` bundles never hit SwiftPM's hardcoded build path.
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Resources")
            ?? Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }

        // 2. Embedded `.bundle` inside `Contents/Resources/` or beside executable.
        var candidateBundleURLs: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidateBundleURLs.append(resURL.appendingPathComponent(resourceBundleName))
        }
        candidateBundleURLs.append(Bundle.main.bundleURL.appendingPathComponent(resourceBundleName))
        let execSibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent(resourceBundleName)
        candidateBundleURLs.append(execSibling)

        for bundleURL in candidateBundleURLs {
            if let nested = Bundle(url: bundleURL),
               let url = nested.url(forResource: name, withExtension: ext, subdirectory: "Resources")
                ?? nested.url(forResource: name, withExtension: ext) {
                return url
            }
        }

        // 3. SwiftPM `Bundle.module` (`swift test` / `swift run`).
        if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Resources")
            ?? Bundle.module.url(forResource: name, withExtension: ext) {
            return url
        }

        return nil
    }

    public static func loadWindowConfiguration() throws -> EffectWindowConfiguration {
        guard let url = locateResource(name: "App.window", ext: "json") else {
            throw ObeliskMacResourceError.missingResource("App.window.json")
        }
        return try EffectWindowConfiguration(contentsOf: url)
    }

    public static func loadBundleScript() throws -> (script: String, byteCount: Int) {
        guard let url = locateResource(name: "App", ext: "jsbundle") else {
            throw ObeliskMacResourceError.missingResource("App.jsbundle")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return (String(decoding: data, as: UTF8.self), data.count)
    }
}

@MainActor
final class ObeliskMacCoordinator {
    let windowConfig: EffectWindowConfiguration
    let script: String
    let sqliteActor: ObeliskSQLiteActor
    let watcher: FSEventsWatcher
    let services: [NativeServiceRegistration]
    private var notificationObservers: [NSObjectProtocol] = []

    init() {
        let env = ProcessInfo.processInfo.environment
        let resolvedPaths = (try? ObeliskPaths.resolve(env: env)) ?? ObeliskResolvedPaths(
            layout: .legacy,
            configDir: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk"),
            dataDir: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk"),
            settingsPath: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk", "settings.json"),
            dbPath: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk", "obelisk.sqlite"),
            writerLockPath: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk", "writer.lock.sqlite"),
            recapDir: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk", "recap"),
            legacyDir: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".obelisk"),
            legacyDbPath: ObeliskPaths.joinPosixPath(ObeliskPaths.defaultHomeDirectory(env: env), ".claude", "obelisk.sqlite")
        )

        self.windowConfig = (try? ObeliskMacResources.loadWindowConfiguration())
            ?? EffectWindowConfiguration(id: "obelisk-main", title: "Obelisk", width: 1180, height: 760)
        self.script = (try? ObeliskMacResources.loadBundleScript().script) ?? ""

        let actor = ObeliskSQLiteActor(paths: resolvedPaths)
        self.sqliteActor = actor

        let fsWatcher = FSEventsWatcher(paths: resolvedPaths) { _ in
            Task {
                await actor.releaseStaleConnectionIfReplaced()
            }
        }
        self.watcher = fsWatcher
        self.services = ObeliskNativeServices.makeAll(
            sqliteActor: actor,
            watcher: fsWatcher,
            env: env
        )

        fsWatcher.start()
        installIdleMemoryObservers()
        installListSelectionObserver()
    }

    private func installIdleMemoryObservers() {
        let center = NotificationCenter.default
        let actor = sqliteActor
        let names: [Notification.Name] = [
            NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task {
                    await actor.releaseMemory()
                }
            }
            notificationObservers.append(token)
        }
    }

    private func installListSelectionObserver() {
        let names: [Notification.Name] = [
            NSTableView.selectionDidChangeNotification,
            NSOutlineView.selectionDidChangeNotification,
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let table = note.object as? NSTableView
                MainActor.assumeIsolated {
                    table?.selectionHighlightStyle = .none
                }
            }
            notificationObservers.append(token)
        }
    }
}

enum ObeliskMacTheme {
    static let accent = dynamicColor(light: 0x9E2A2B, dark: 0xE07B58)
    static let sidebar = dynamicColor(light: 0xEAE6DD, dark: 0x121212)

    private static func dynamicColor(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

@MainActor
struct ObeliskMacApp: App {
    @State private var coordinator = ObeliskMacCoordinator()

    var body: some Scene {
        EffectWindow(coordinator.windowConfig) {
            EffectSwiftUISurface(
                script: coordinator.script,
                services: coordinator.services
            )
            .scrollContentBackground(.hidden)
            .tint(ObeliskMacTheme.accent)
            .background(ObeliskMacTheme.sidebar.ignoresSafeArea())
        }
    }
}

private struct SmokeReport: Codable, Sendable {
    let ok: Bool
    let window_id: String
    let bundle_bytes: Int
    let layout: String
    let db_path: String
    let db_exists: Bool
    let session_count: Int
    let resource_load_ms: Double
    let bootstrap_ms: Double
    let catalogue_ms: Double
    let total_ms: Double
}

@main
@MainActor
enum ObeliskMacLauncher {
    static func main() {
        if CommandLine.arguments.contains("--verify-smoke") {
            let semaphore = DispatchSemaphore(value: 0)
            final class ExitBox: @unchecked Sendable {
                var status: Int32 = 0
            }
            let exitBox = ExitBox()
            Task.detached(priority: .userInitiated) {
                do {
                    try await runVerifySmoke()
                    exitBox.status = 0
                } catch {
                    FileHandle.standardError.write(
                        Data("{\"ok\":false,\"error\":\(String(reflecting: error.localizedDescription))}\n".utf8)
                    )
                    exitBox.status = 1
                }
                semaphore.signal()
            }
            semaphore.wait()
            exit(exitBox.status)
        }

        ObeliskMacApp.main()
    }

    nonisolated private static func durationMilliseconds(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1_000.0 + Double(c.attoseconds) / 1_000_000_000_000_000.0
    }

    nonisolated private static func runVerifySmoke() async throws {
        let clock = ContinuousClock()
        let t0 = clock.now

        let windowConfig = try ObeliskMacResources.loadWindowConfiguration()
        let (_, bundleBytes) = try ObeliskMacResources.loadBundleScript()
        let t1 = clock.now

        let actor = try ObeliskSQLiteActor()
        let bootstrap = try await actor.getBootstrap()
        let t2 = clock.now

        let catalogue = try await actor.queryCatalogue(CatalogueInput(limit: 60, offset: 0))
        let t3 = clock.now

        let report = SmokeReport(
            ok: true,
            window_id: windowConfig.id,
            bundle_bytes: bundleBytes,
            layout: bootstrap.layout.rawValue,
            db_path: bootstrap.db_path,
            db_exists: bootstrap.db_exists,
            session_count: catalogue.sessions.count,
            resource_load_ms: durationMilliseconds(t0.duration(to: t1)),
            bootstrap_ms: durationMilliseconds(t1.duration(to: t2)),
            catalogue_ms: durationMilliseconds(t2.duration(to: t3)),
            total_ms: durationMilliseconds(t0.duration(to: t3))
        )
        let jsonData = try JSONEncoder().encode(report)
        FileHandle.standardOutput.write(jsonData)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}
#endif
