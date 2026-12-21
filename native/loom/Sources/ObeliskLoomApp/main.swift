// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import ObeliskLoomCore

#if os(macOS)
import AppKit
@preconcurrency import LoomCompiler
@preconcurrency import LoomCore
@preconcurrency import LoomUI
import QuartzCore
#endif

// MARK: - CLI Options

struct ObeliskCLIOptions: Equatable, Sendable {
    var explicitDbPath: String?
    var measure: Bool = false
    var verifyLoom: Bool = false
    var showHelp: Bool = false
}

enum ObeliskCLIParseError: Error, CustomStringConvertible, LocalizedError {
    case missingDatabasePath
    case unknownArgument(String)

    var description: String {
        switch self {
        case .missingDatabasePath:
            return "--db requires a path argument (for example: --db ~/.obelisk/obelisk.sqlite)"
        case let .unknownArgument(arg):
            return "Unknown option '\(arg)'; run 'obelisk-loom --help' for usage"
        }
    }

    var errorDescription: String? {
        description
    }
}

enum ObeliskCLI {
    static let usageText = """
    Usage: obelisk-loom [options]

    Stage 1 native Loom read-only viewer for Obelisk SQLite indexes.

    Options:
      --db <path>      Open an explicit obelisk.sqlite file instead of resolving default paths
      --measure        Measure cold DB open, initial query, Loom compile, first frame, and memory (JSON)
      --verify-loom    Verify bundled Loom/app.loom and Loom/obelisk.library.json match HostDispatcher
      -h, --help       Show this help message and exit

    Environment:
      OBELISK_HOME     Override Obelisk config & data directory (must be absolute or start with ~)
      OBELISK_USE_XDG  Set to '1' to use XDG_CONFIG_HOME/obelisk and XDG_DATA_HOME/obelisk when ~/.obelisk is absent
      OBELISK_BIN      Explicit path to 'obelisk' CLI executable for index rebuilds
    """

    static func parseArguments(_ rawArgs: [String]) throws -> ObeliskCLIOptions {
        var options = ObeliskCLIOptions()
        let args = Array(rawArgs.dropFirst())
        var index = 0

        while index < args.count {
            let arg = args[index]
            switch arg {
            case "-h", "--help":
                options.showHelp = true
                index += 1

            case "--measure":
                options.measure = true
                index += 1

            case "--verify-loom":
                options.verifyLoom = true
                index += 1

            case "--db":
                guard index + 1 < args.count else {
                    throw ObeliskCLIParseError.missingDatabasePath
                }
                let next = args[index + 1]
                guard !next.isEmpty else {
                    throw ObeliskCLIParseError.missingDatabasePath
                }
                options.explicitDbPath = next
                index += 2

            default:
                if arg.hasPrefix("--db=") {
                    let value = String(arg.dropFirst("--db=".count))
                    guard !value.isEmpty else {
                        throw ObeliskCLIParseError.missingDatabasePath
                    }
                    options.explicitDbPath = value
                    index += 1
                } else if arg.hasPrefix("-psn_") {
                    // Ignore macOS LaunchServices process serial number flag.
                    index += 1
                } else if arg.hasPrefix("-NS") || arg.hasPrefix("-Apple") {
                    // Ignore standard Cocoa/AppKit LaunchServices runtime defaults.
                    if index + 1 < args.count && (args[index + 1] == "YES" || args[index + 1] == "NO") {
                        index += 2
                    } else {
                        index += 1
                    }
                } else {
                    throw ObeliskCLIParseError.unknownArgument(arg)
                }
            }
        }

        return options
    }

    static func writeStderr(_ message: String) {
        let line = message.hasSuffix("\n") ? message : message + "\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    static func encodePrettyJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    static func run() -> Never {
        let options: ObeliskCLIOptions
        do {
            options = try parseArguments(CommandLine.arguments)
        } catch {
            writeStderr("error: \(error)")
            exit(2)
        }

        if options.showHelp {
            print(usageText)
            exit(0)
        }

        if options.verifyLoom {
            do {
                let report = try LoomBundleVerifier.verify()
                print(try encodePrettyJSON(report))
                exit(0)
            } catch {
                writeStderr("error: \(error)")
                exit(1)
            }
        }

        let paths: ObeliskPaths
        if let explicitDbPath = options.explicitDbPath {
            paths = ObeliskPaths.forExplicitDatabase(dbPath: explicitDbPath)
        } else {
            do {
                paths = try ObeliskPaths.resolve()
            } catch let pathError as ObeliskPathError {
                writeStderr("error: \(pathError.description)")
                exit(2)
            } catch {
                writeStderr("error: \(error)")
                exit(2)
            }
        }

        #if os(macOS)
        MainActor.assumeIsolated {
            if options.measure {
                MacOSAppHost.runMeasureAndExit(paths: paths)
            } else {
                MacOSAppHost.runInteractiveAndExit(paths: paths)
            }
        }
        #else
        HeadlessLinuxHost.runAndExit(paths: paths, measure: options.measure)
        #endif
    }
}

// MARK: - macOS Native AppKit + LoomUI Host

#if os(macOS)
@MainActor
final class ObeliskAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    weak var loomView: LoomView?
    var bridge: LoomBridge?
    var watcher: FSEventsWatcher?
    var appearanceObservation: NSKeyValueObservation?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        watcher?.stop()
        watcher = nil
    }

    func applyCurrentAppearance() {
        guard let loomView else { return }
        let isDark = NSApplication.shared.effectiveAppearance.loomIsDark
        loomView.theme = isDark ? .dark : .light
    }

    @objc func showSessionsTab(_ sender: Any?) {
        _ = loomView?.runtime.handle("key", [.string("1"), .list([.string("cmd")])])
    }

    @objc func showMemoriesTab(_ sender: Any?) {
        _ = loomView?.runtime.handle("key", [.string("2"), .list([.string("cmd")])])
    }

    @objc func showSettingsTab(_ sender: Any?) {
        _ = loomView?.runtime.handle("key", [.string("3"), .list([.string("cmd")])])
    }

    @objc func refreshActiveView(_ sender: Any?) {
        _ = loomView?.runtime.handle("key", [.string("r"), .list([.string("cmd")])])
    }
}

@MainActor
enum MacOSAppHost {
    private static let defaultWindowRect = NSRect(x: 0, y: 0, width: 1240, height: 800)
    private static let minimumWindowSize = NSSize(width: 900, height: 600)

    static func runMeasureAndExit(paths: ObeliskPaths) -> Never {
        do {
            let loomDirURL = try LoomBundleVerifier.locateBundledLoomDirectory()
            let appLoomURL = loomDirURL.appendingPathComponent("app.loom")
            guard FileManager.default.fileExists(atPath: appLoomURL.path) else {
                throw LoomBundleVerificationError.missingResourceFile(appLoomURL.path)
            }

            let app = NSApplication.shared
            _ = app.setActivationPolicy(.accessory)

            let dispatcher = HostDispatcher(paths: paths)
            let bridge = LoomBridge(dispatcher: dispatcher, watcher: nil)
            let libraries = bridge.makeLibraries()
            LoomHostProfile.current = LoomHostProfile(
                name: "Obelisk",
                prelude: { nil },
                libraries: { libraries }
            )

            let report = try MeasureRunner.measure(dispatcher: dispatcher) { initialBridgeState in
                try MainActor.assumeIsolated {
                    let tCompileStart = DispatchTime.now().uptimeNanoseconds
                    let source = try String(contentsOf: appLoomURL, encoding: .utf8)
                    let document = try LoomCompiler.compile(
                        source,
                        prelude: nil,
                        libraries: libraries,
                        trust: .app,
                        modules: LoomModules.fileResolver(root: loomDirURL),
                        sourceID: appLoomURL.path
                    )
                    let tCompileEnd = DispatchTime.now().uptimeNanoseconds
                    let compileMs = Double(tCompileEnd &- tCompileStart) / 1_000_000.0

                    let tFrameStart = DispatchTime.now().uptimeNanoseconds
                    let initialSlots = LoomValueConverter.toLoomState(initialBridgeState)
                    let isDark = app.effectiveAppearance.loomIsDark
                    let context = makeUIContext(isDark: isDark, libraries: libraries)
                    let loomView = LoomView(
                        document: document,
                        context: context,
                        initialState: initialSlots,
                        frame: defaultWindowRect,
                        trust: .app,
                        startsSources: false,
                        rendersInitially: false
                    )
                    configureRowHeightHint(on: loomView)

                    let offscreenWindow = NSWindow(
                        contentRect: defaultWindowRect,
                        styleMask: [.borderless],
                        backing: .buffered,
                        defer: true
                    )
                    offscreenWindow.isReleasedWhenClosed = false
                    offscreenWindow.contentView = loomView

                    loomView.updateNow()
                    CATransaction.flush()

                    let tFrameEnd = DispatchTime.now().uptimeNanoseconds
                    let firstFrameMs = Double(tFrameEnd &- tFrameStart) / 1_000_000.0

                    offscreenWindow.contentView = nil
                    offscreenWindow.close()
                    return (compileMs: compileMs, firstFrameMs: firstFrameMs)
                }
            }

            print(try report.toJSONString(prettyPrinted: true))
            fflush(stdout)
            exit(0)
        } catch {
            ObeliskCLI.writeStderr("error: \(error)")
            exit(1)
        }
    }

    static func runInteractiveAndExit(paths: ObeliskPaths) -> Never {
        do {
            let loomDirURL = try LoomBundleVerifier.locateBundledLoomDirectory()
            let appLoomURL = loomDirURL.appendingPathComponent("app.loom")
            guard FileManager.default.fileExists(atPath: appLoomURL.path) else {
                throw LoomBundleVerificationError.missingResourceFile(appLoomURL.path)
            }

            let app = NSApplication.shared
            _ = app.setActivationPolicy(.regular)

            let dispatcher = HostDispatcher(paths: paths)
            let watcher = FSEventsWatcher(
                dispatcher: dispatcher,
                directories: [paths.dataDir, paths.configDir]
            )
            let bridge = LoomBridge(dispatcher: dispatcher, watcher: watcher)
            let libraries = bridge.makeLibraries()

            LoomHostProfile.current = LoomHostProfile(
                name: "Obelisk",
                prelude: { nil },
                libraries: { libraries }
            )

            let source = try String(contentsOf: appLoomURL, encoding: .utf8)
            let document = try LoomCompiler.compile(
                source,
                prelude: nil,
                libraries: libraries,
                trust: .app,
                modules: LoomModules.fileResolver(root: loomDirURL),
                sourceID: appLoomURL.path
            )

            let initialBridgeState = try dispatcher.buildInitialState()
            let initialSlots = LoomValueConverter.toLoomState(initialBridgeState)
            let isDark = app.effectiveAppearance.loomIsDark
            let context = makeUIContext(isDark: isDark, libraries: libraries)

            let loomView = LoomView(
                document: document,
                context: context,
                initialState: initialSlots,
                frame: defaultWindowRect,
                trust: .app
            )
            loomView.autoresizingMask = [.width, .height]
            configureRowHeightHint(on: loomView)

            let delegate = ObeliskAppDelegate()
            delegate.loomView = loomView
            delegate.bridge = bridge
            delegate.watcher = watcher

            app.delegate = delegate
            app.mainMenu = buildMainMenu(delegate: delegate)

            let window = NSWindow(
                contentRect: defaultWindowRect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Obelisk"
            window.isReleasedWhenClosed = false
            window.minSize = minimumWindowSize
            window.contentMinSize = minimumWindowSize
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.delegate = delegate
            window.contentView = loomView
            delegate.window = window

            delegate.appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak delegate] _, _ in
                Task { @MainActor [weak delegate] in
                    delegate?.applyCurrentAppearance()
                }
            }

            watcher.start()

            window.center()
            window.makeKeyAndOrderFront(nil)
            app.activate()
            app.run()
            exit(0)
        } catch {
            ObeliskCLI.writeStderr("error: \(error)")
            exit(1)
        }
    }

    private static func makeUIContext(isDark: Bool, libraries: LoomLibraries) -> LoomUIContext {
        var context = LoomUIContext(
            theme: isDark ? .dark : .light,
            localize: { $0 }
        )
        context.libraries = libraries
        context.copyText = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
        return context
    }

    private static func configureRowHeightHint(on loomView: LoomView) {
        loomView.runtime.rowHeightHint = { _, item in
            guard case let .record(record) = item else { return nil }
            if record["isQuiet"] != nil, record["messageCount"] != nil {
                return 44
            }
            if record["messageUuid"] != nil, record["snippet"] != nil {
                return 64
            }
            if record["anchorsCount"] != nil, record["isArchived"] != nil {
                return 56
            }
            if record["vendor"] != nil, record["statusText"] != nil {
                return 52
            }
            if let kind = record["kind"]?.asString, record["toolCalls"] != nil {
                switch kind {
                case "meta", "thinking":
                    return 38
                case "skill", "workflow":
                    return 88
                default:
                    let textBytes = record["text"]?.asString?.utf8.count ?? 0
                    let approxLines = max(1, min(14, (textBytes + 79) / 80))
                    let toolCallCount = record["toolCalls"]?.asList?.count ?? 0
                    return CGFloat(64 + approxLines * 18 + min(8, toolCallCount) * 34)
                }
            }
            return nil
        }
    }

    private static func buildMainMenu(delegate: ObeliskAppDelegate) -> NSMenu {
        let mainMenu = NSMenu()

        // 1. Application Menu ("Obelisk")
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Obelisk")
        appMenu.addItem(
            withTitle: "About Obelisk",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(
            withTitle: "Hide Obelisk",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        let hideOthersItem = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(
            withTitle: "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(
            withTitle: "Quit Obelisk",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu

        // 2. Edit Menu ("Edit") — routes Cmd+Z / Cmd+X / Cmd+C / Cmd+V / Cmd+A through AppKit responder chain
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(
            withTitle: "Undo",
            action: NSSelectorFromString("undo:"),
            keyEquivalent: "z"
        )
        let redoItem = NSMenuItem(
            title: "Redo",
            action: NSSelectorFromString("redo:"),
            keyEquivalent: "Z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(
            withTitle: "Cut",
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x"
        )
        editMenu.addItem(
            withTitle: "Copy",
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        )
        editMenu.addItem(
            withTitle: "Paste",
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: "Select All",
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu

        // 3. View Menu ("View")
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")

        let sessionsTabItem = NSMenuItem(
            title: "Sessions",
            action: #selector(ObeliskAppDelegate.showSessionsTab(_:)),
            keyEquivalent: "1"
        )
        sessionsTabItem.target = delegate
        viewMenu.addItem(sessionsTabItem)

        let memoriesTabItem = NSMenuItem(
            title: "Memories",
            action: #selector(ObeliskAppDelegate.showMemoriesTab(_:)),
            keyEquivalent: "2"
        )
        memoriesTabItem.target = delegate
        viewMenu.addItem(memoriesTabItem)

        let settingsTabItem = NSMenuItem(
            title: "Settings",
            action: #selector(ObeliskAppDelegate.showSettingsTab(_:)),
            keyEquivalent: "3"
        )
        settingsTabItem.target = delegate
        viewMenu.addItem(settingsTabItem)

        viewMenu.addItem(NSMenuItem.separator())

        let refreshItem = NSMenuItem(
            title: "Refresh",
            action: #selector(ObeliskAppDelegate.refreshActiveView(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = delegate
        viewMenu.addItem(refreshItem)

        viewMenu.addItem(NSMenuItem.separator())

        let fullScreenItem = NSMenuItem(
            title: "Toggle Full Screen",
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreenItem.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fullScreenItem)
        viewMenuItem.submenu = viewMenu

        // 4. Window Menu ("Window")
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(
            withTitle: "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: "Zoom",
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(
            withTitle: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        windowMenuItem.submenu = windowMenu
        NSApplication.shared.windowsMenu = windowMenu

        return mainMenu
    }
}
#else

// MARK: - Linux Headless Host

private struct HeadlessSummaryReport: Codable, Equatable, Sendable {
    let platform: String
    let dbPath: String
    let layout: String
    let initialized: Bool
    let sessions: Int
    let quietSessions: Int
    let memories: Int
    let archivedMemories: Int
    let bundledLoomBytes: Int
    let libraryFunctions: Int
}

enum HeadlessLinuxHost {
    static func runAndExit(paths: ObeliskPaths, measure: Bool) -> Never {
        do {
            let bundleReport = try LoomBundleVerifier.verify()
            let dispatcher = HostDispatcher(paths: paths)

            if measure {
                let report = try MeasureRunner.measure(dispatcher: dispatcher)
                print(try report.toJSONString(prettyPrinted: true))
                fflush(stdout)
                exit(0)
            }

            let initial = try dispatcher.buildInitialState()
            let summary = HeadlessSummaryReport(
                platform: "linux-headless",
                dbPath: paths.dbPath,
                layout: paths.layout.rawValue,
                initialized: initial["initialized"]?.asBool ?? false,
                sessions: initial["totalSessions"]?.asInt ?? 0,
                quietSessions: initial["quietSessions"]?.asInt ?? 0,
                memories: initial["activeMemories"]?.asInt ?? 0,
                archivedMemories: initial["archivedMemories"]?.asInt ?? 0,
                bundledLoomBytes: bundleReport.appLoomBytes,
                libraryFunctions: bundleReport.functionCount
            )
            print(try ObeliskCLI.encodePrettyJSON(summary))
            fflush(stdout)
            exit(0)
        } catch {
            ObeliskCLI.writeStderr("error: \(error)")
            exit(1)
        }
    }
}
#endif

ObeliskCLI.run()
