// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

public enum ObeliskStorageLayout: String, Sendable, Equatable, Codable {
    case custom
    case legacy
    case xdg
}

public enum ObeliskPathError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case invalidObeliskHome(String)

    public var description: String {
        "OBELISK_HOME must be an absolute path or begin with ~"
    }

    public var errorDescription: String? {
        description
    }
}

public struct BuiltinProviderDescriptor: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let name: String
    public let vendor: String
    public let color: String
    public let defaultRoot: String
    public let requiresExplicitRoot: Bool
    public let rootResolutionReason: String?

    public init(
        id: String,
        name: String,
        vendor: String,
        color: String,
        defaultRoot: String,
        requiresExplicitRoot: Bool = false,
        rootResolutionReason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.color = color
        self.defaultRoot = defaultRoot
        self.requiresExplicitRoot = requiresExplicitRoot
        self.rootResolutionReason = rootResolutionReason
    }
}

public struct CopilotEditionsSettings: Sendable, Equatable, Codable {
    public var stable: Bool
    public var insiders: Bool

    public init(stable: Bool = true, insiders: Bool = true) {
        self.stable = stable
        self.insiders = insiders
    }
}

public struct PersistedProviderSettings: Sendable, Equatable {
    public static let supportedEditorSchemes: Set<String> = [
        "vscode",
        "vscode-insiders",
        "cursor",
        "windsurf",
        "zed",
    ]
    public static let defaultEditorScheme = "vscode"

    public var raw: [String: BridgeValue]
    public var providerRoots: [String: BridgeValue]?
    public var copilotEditions: CopilotEditionsSettings
    public var autoRefresh: Bool
    public var editorScheme: String
    public var recapDir: String?

    public init(
        raw: [String: BridgeValue] = [:],
        providerRoots: [String: BridgeValue]? = nil,
        copilotEditions: CopilotEditionsSettings = CopilotEditionsSettings(),
        autoRefresh: Bool = true,
        editorScheme: String = PersistedProviderSettings.defaultEditorScheme,
        recapDir: String? = nil
    ) {
        self.raw = raw
        self.providerRoots = providerRoots
        self.copilotEditions = copilotEditions
        self.autoRefresh = autoRefresh
        self.editorScheme = Self.supportedEditorSchemes.contains(editorScheme)
            ? editorScheme
            : Self.defaultEditorScheme
        self.recapDir = recapDir
    }
}

public struct SettingsReadResult: Sendable, Equatable {
    public let ok: Bool
    public let settings: PersistedProviderSettings
    public let error: String?

    public init(ok: Bool, settings: PersistedProviderSettings = PersistedProviderSettings(), error: String? = nil) {
        self.ok = ok
        self.settings = settings
        self.error = error
    }
}

public struct ObeliskPaths: Sendable, Equatable, Codable {
    public static let legacyStorageDocURL = "https://github.com/tommy0103/obelisk#advanced-configuration"

    public static var defaultPlatformIsMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    public let layout: ObeliskStorageLayout
    public let homeDir: String
    public let configDir: String
    public let dataDir: String
    public let settingsPath: String
    public let dbPath: String
    public let writerLockPath: String
    public let recapDir: String
    public let legacyDir: String
    public let legacyDbPath: String

    public var spotlightExclusionPath: String {
        Self.joinPosix(dataDir, ".metadata_never_index")
    }

    public init(
        layout: ObeliskStorageLayout,
        homeDir: String,
        configDir: String,
        dataDir: String,
        settingsPath: String,
        dbPath: String,
        writerLockPath: String,
        recapDir: String,
        legacyDir: String,
        legacyDbPath: String
    ) {
        self.layout = layout
        self.homeDir = homeDir
        self.configDir = configDir
        self.dataDir = dataDir
        self.settingsPath = settingsPath
        self.dbPath = dbPath
        self.writerLockPath = writerLockPath
        self.recapDir = recapDir
        self.legacyDir = legacyDir
        self.legacyDbPath = legacyDbPath
    }

    public static func forExplicitDatabase(
        dbPath: String,
        homeDir: String = NSHomeDirectory()
    ) -> ObeliskPaths {
        let home = normalizeAbsoluteOrFallbackHome(homeDir)
        let expanded = expandTilde(dbPath, homeDir: home)
        let resolvedDbPath: String
        if expanded.hasPrefix("/") {
            resolvedDbPath = normalizePosixPath(expanded)
        } else {
            let cwd = FileManager.default.currentDirectoryPath
            resolvedDbPath = normalizePosixPath(joinPosix(cwd, expanded))
        }
        let parentDir = dirnamePosix(resolvedDbPath)
        let legacyDir = joinPosix(home, ".obelisk")
        let legacyDbPath = joinPosix(joinPosix(home, ".claude"), "obelisk.sqlite")
        return ObeliskPaths(
            layout: .custom,
            homeDir: home,
            configDir: parentDir,
            dataDir: parentDir,
            settingsPath: joinPosix(parentDir, "settings.json"),
            dbPath: resolvedDbPath,
            writerLockPath: joinPosix(parentDir, "writer.lock.sqlite"),
            recapDir: joinPosix(parentDir, "recap"),
            legacyDir: legacyDir,
            legacyDbPath: legacyDbPath
        )
    }

    public static func resolve(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String = NSHomeDirectory(),
        pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> ObeliskPaths {
        let home = normalizeAbsoluteOrFallbackHome(homeDir)
        let legacyDir = joinPosix(home, ".obelisk")
        let legacyDbPath = joinPosix(joinPosix(home, ".claude"), "obelisk.sqlite")

        let configuredHome = try absoluteEnvPath(
            env["OBELISK_HOME"],
            homeDir: home,
            name: "OBELISK_HOME",
            expandHome: true
        )

        let layout: ObeliskStorageLayout
        let configDir: String
        let dataDir: String

        if let configuredHome {
            layout = .custom
            configDir = configuredHome
            dataDir = configuredHome
        } else if pathExists(legacyDir) {
            layout = .legacy
            configDir = legacyDir
            dataDir = legacyDir
        } else if env["OBELISK_USE_XDG"] == "1" {
            layout = .xdg
            let xdgConfig = (try? absoluteEnvPath(
                env["XDG_CONFIG_HOME"],
                homeDir: home,
                name: "XDG_CONFIG_HOME",
                expandHome: false
            )) ?? joinPosix(home, ".config")
            let xdgData = (try? absoluteEnvPath(
                env["XDG_DATA_HOME"],
                homeDir: home,
                name: "XDG_DATA_HOME",
                expandHome: false
            )) ?? joinPosix(joinPosix(home, ".local"), "share")
            configDir = joinPosix(xdgConfig, "obelisk")
            dataDir = joinPosix(xdgData, "obelisk")
        } else {
            layout = .legacy
            configDir = legacyDir
            dataDir = legacyDir
        }

        return ObeliskPaths(
            layout: layout,
            homeDir: home,
            configDir: configDir,
            dataDir: dataDir,
            settingsPath: joinPosix(configDir, "settings.json"),
            dbPath: joinPosix(dataDir, "obelisk.sqlite"),
            writerLockPath: joinPosix(dataDir, "writer.lock.sqlite"),
            recapDir: joinPosix(dataDir, "recap"),
            legacyDir: legacyDir,
            legacyDbPath: legacyDbPath
        )
    }

    public static func warnLegacyStorageIgnored(
        _ paths: ObeliskPaths,
        pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        warn: (String) -> Void = { _ in }
    ) -> String? {
        if paths.layout == .legacy { return nil }
        if normalizePosixPath(paths.legacyDbPath) == normalizePosixPath(paths.dbPath) { return nil }
        if !pathExists(paths.legacyDbPath) { return nil }
        warn(
            "Obelisk legacy database at \(paths.legacyDbPath) was not copied to the selected layout. "
                + "Move it manually if needed; see \(legacyStorageDocURL)"
        )
        return paths.legacyDbPath
    }

    // MARK: - Settings & Built-in Providers

    public static func readPersistedSettings(at settingsPath: String) -> SettingsReadResult {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: settingsPath))
        } catch let error as NSError {
            if (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
                || (error.domain == NSPOSIXErrorDomain && error.code == ENOENT)
            {
                return SettingsReadResult(ok: true, settings: PersistedProviderSettings(), error: nil)
            }
            return SettingsReadResult(
                ok: false,
                settings: PersistedProviderSettings(),
                error: "Unable to read Obelisk settings at \(settingsPath): \(error.localizedDescription)"
            )
        }

        let decoded: BridgeValue
        do {
            decoded = try BridgeValue.fromJSONData(data)
        } catch {
            return SettingsReadResult(
                ok: false,
                settings: PersistedProviderSettings(),
                error: "Unable to read Obelisk settings at \(settingsPath): \(error)"
            )
        }

        guard case let .record(object) = decoded else {
            return SettingsReadResult(
                ok: false,
                settings: PersistedProviderSettings(),
                error: "Obelisk settings are not an object: \(settingsPath)"
            )
        }

        var providerRoots: [String: BridgeValue]? = nil
        if let rawRoots = object["providerRoots"], rawRoots != .null {
            guard case let .record(rootsMap) = rawRoots else {
                return SettingsReadResult(
                    ok: false,
                    settings: PersistedProviderSettings(),
                    error: "Obelisk providerRoots are not an object: \(settingsPath)"
                )
            }
            providerRoots = rootsMap
        }

        var copilotEditions = CopilotEditionsSettings()
        if case let .record(editionsMap) = object["copilotEditions"] {
            if case let .bool(stable) = editionsMap["stable"], stable == false {
                copilotEditions.stable = false
            }
            if case let .bool(insiders) = editionsMap["insiders"], insiders == false {
                copilotEditions.insiders = false
            }
        }

        let autoRefresh: Bool
        if case let .bool(flag) = object["autoRefresh"], flag == false {
            autoRefresh = false
        } else {
            autoRefresh = true
        }

        let rawScheme = object["editorScheme"]?.asString ?? PersistedProviderSettings.defaultEditorScheme
        let editorScheme = PersistedProviderSettings.supportedEditorSchemes.contains(rawScheme)
            ? rawScheme
            : PersistedProviderSettings.defaultEditorScheme

        let recapDir: String?
        if let rawRecap = object["recapDir"]?.asString,
           !rawRecap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            recapDir = rawRecap
        } else {
            recapDir = nil
        }

        return SettingsReadResult(
            ok: true,
            settings: PersistedProviderSettings(
                raw: object,
                providerRoots: providerRoots,
                copilotEditions: copilotEditions,
                autoRefresh: autoRefresh,
                editorScheme: editorScheme,
                recapDir: recapDir
            ),
            error: nil
        )
    }

    public static func defaultCopilotUserDataRoots(
        homeDir: String = NSHomeDirectory(),
        env: [String: String] = ProcessInfo.processInfo.environment,
        platformIsMacOS: Bool = defaultPlatformIsMacOS
    ) -> [String] {
        let home = normalizeAbsoluteOrFallbackHome(homeDir)
        if platformIsMacOS {
            let base = joinPosix(joinPosix(home, "Library"), "Application Support")
            return [
                joinPosix(joinPosix(base, "Code"), "User"),
                joinPosix(joinPosix(base, "Code - Insiders"), "User"),
            ]
        }
        let base: String
        if let xdg = env["XDG_CONFIG_HOME"],
           !xdg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           xdg.hasPrefix("/")
        {
            base = normalizePosixPath(xdg)
        } else {
            base = joinPosix(home, ".config")
        }
        return [
            joinPosix(joinPosix(base, "Code"), "User"),
            joinPosix(joinPosix(base, "Code - Insiders"), "User"),
        ]
    }

    public static func builtinProviders(
        homeDir: String = NSHomeDirectory(),
        env: [String: String] = ProcessInfo.processInfo.environment,
        platformIsMacOS: Bool = defaultPlatformIsMacOS
    ) -> [BuiltinProviderDescriptor] {
        let home = normalizeAbsoluteOrFallbackHome(homeDir)
        let codexDefault: String
        if let codexHome = env["CODEX_HOME"],
           let resolvedCodex = configuredProviderPath(codexHome, homeDir: home)
        {
            codexDefault = resolvedCodex
        } else {
            codexDefault = joinPosix(home, ".codex")
        }

        let copilotDefault = defaultCopilotUserDataRoots(
            homeDir: home,
            env: env,
            platformIsMacOS: platformIsMacOS
        )[0]

        let kiroDefault: String
        if platformIsMacOS {
            kiroDefault = joinPosix(
                joinPosix(joinPosix(joinPosix(home, "Library"), "Application Support"), "kiro-cli"),
                "data.sqlite3"
            )
        } else {
            kiroDefault = joinPosix(
                joinPosix(joinPosix(joinPosix(home, ".local"), "share"), "kiro-cli"),
                "data.sqlite3"
            )
        }

        return [
            BuiltinProviderDescriptor(
                id: "antigravity",
                name: "Antigravity",
                vendor: "Google",
                color: "#1a73e8",
                defaultRoot: joinPosix(joinPosix(home, ".gemini"), "antigravity")
            ),
            BuiltinProviderDescriptor(
                id: "antigravity-cli",
                name: "Antigravity CLI",
                vendor: "Google",
                color: "#4f8cff",
                defaultRoot: joinPosix(joinPosix(home, ".gemini"), "antigravity-cli")
            ),
            BuiltinProviderDescriptor(
                id: "claude",
                name: "Claude Code",
                vendor: "Anthropic",
                color: "#d97757",
                defaultRoot: joinPosix(home, ".claude")
            ),
            BuiltinProviderDescriptor(
                id: "codex",
                name: "Codex",
                vendor: "OpenAI",
                color: "#10a37f",
                defaultRoot: codexDefault
            ),
            BuiltinProviderDescriptor(
                id: "codexhost-antigravity",
                name: "CodexHost Antigravity",
                vendor: "CodexHost",
                color: "#6784ff",
                defaultRoot: joinPosix(home, ".codexhost")
            ),
            BuiltinProviderDescriptor(
                id: "copilot",
                name: "GitHub Copilot",
                vendor: "GitHub",
                color: "#8957e5",
                defaultRoot: copilotDefault
            ),
            BuiltinProviderDescriptor(
                id: "deepseek",
                name: "DeepSeek Harness",
                vendor: "DeepSeek",
                color: "#4d6bfe",
                defaultRoot: joinPosix(joinPosix(home, ".dsh"), "sessions")
            ),
            BuiltinProviderDescriptor(
                id: "devin",
                name: "Devin",
                vendor: "Cognition",
                color: "#14b8a6",
                defaultRoot: joinPosix(joinPosix(joinPosix(joinPosix(home, ".local"), "share"), "devin"), "cli")
            ),
            BuiltinProviderDescriptor(
                id: "dsbot",
                name: "DS Bot",
                vendor: "Fei2411",
                color: "#06b6d4",
                defaultRoot: joinPosix(joinPosix(home, ".ds-bot"), "sessions")
            ),
            BuiltinProviderDescriptor(
                id: "hermes",
                name: "Hermes Agent",
                vendor: "Nous Research",
                color: "#FFD700",
                defaultRoot: joinPosix(home, ".hermes")
            ),
            BuiltinProviderDescriptor(
                id: "kimi",
                name: "Kimi Code",
                vendor: "Moonshot AI",
                color: "#6d6afc",
                defaultRoot: joinPosix(home, ".kimi-code")
            ),
            BuiltinProviderDescriptor(
                id: "kiro",
                name: "Kiro",
                vendor: "AWS",
                color: "#9046ff",
                defaultRoot: kiroDefault
            ),
            BuiltinProviderDescriptor(
                id: "minimax",
                name: "MiniMax Code",
                vendor: "MiniMax",
                color: "#f43f5e",
                defaultRoot: joinPosix(home, ".minimax")
            ),
            BuiltinProviderDescriptor(
                id: "omp",
                name: "OMP",
                vendor: "Oh My Pi",
                color: "#8b5cf6",
                defaultRoot: joinPosix(joinPosix(joinPosix(home, ".omp"), "agent"), "sessions")
            ),
            BuiltinProviderDescriptor(
                id: "opencode",
                name: "OpenCode",
                vendor: "Anomaly",
                color: "#0ea5e9",
                defaultRoot: joinPosix(joinPosix(joinPosix(home, ".local"), "share"), "opencode")
            ),
            BuiltinProviderDescriptor(
                id: "pi",
                name: "Pi",
                vendor: "Pi",
                color: "#f59e0b",
                defaultRoot: joinPosix(joinPosix(joinPosix(home, ".pi"), "agent"), "sessions")
            ),
            BuiltinProviderDescriptor(
                id: "zcode",
                name: "ZCode",
                vendor: "Z.ai",
                color: "#3b82f6",
                defaultRoot: joinPosix(joinPosix(home, ".zcode"), "cli")
            ),
        ]
    }

    public static func resolveProviderStatuses(
        paths: ObeliskPaths,
        settingsResult: SettingsReadResult? = nil,
        statsBySource: [String: (sessionCount: Int, lastIndexed: String)] = [:],
        env: [String: String] = ProcessInfo.processInfo.environment,
        platformIsMacOS: Bool = defaultPlatformIsMacOS,
        pathExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [ProviderStatusSummary] {
        let home = paths.homeDir
        let persistedResult = settingsResult ?? readPersistedSettings(at: paths.settingsPath)
        let persisted = persistedResult.settings
        let catalog = builtinProviders(homeDir: home, env: env, platformIsMacOS: platformIsMacOS)
        let copilotDefaults = defaultCopilotUserDataRoots(homeDir: home, env: env, platformIsMacOS: platformIsMacOS)

        var resolvedRoots: [String: String] = [:]
        var invalidReasons: [String: String] = [:]

        for descriptor in catalog {
            let modernRaw = persisted.providerRoots?[descriptor.id]
            let legacyRaw = persisted.raw["\(descriptor.id)Dir"]
            let hasModern = modernRaw != nil && modernRaw != .null
            let hasLegacy = legacyRaw != nil && legacyRaw != .null

            if hasModern || hasLegacy {
                let rawValue = hasModern ? modernRaw! : legacyRaw!
                if (descriptor.id == "claude" || descriptor.id == "codex"), case let .list(items) = rawValue {
                    if items.isEmpty {
                        invalidReasons[descriptor.id] = descriptor.id == "claude"
                            ? "Configured claude root list must not be empty"
                            : "Configured codex roots must be a non-empty list of absolute or ~-prefixed paths"
                    } else {
                        var validList: [String] = []
                        var failed = false
                        for item in items {
                            if let str = item.asString, let resolved = configuredProviderPath(str, homeDir: home) {
                                validList.append(resolved)
                            } else {
                                failed = true
                                break
                            }
                        }
                        if failed || validList.isEmpty {
                            invalidReasons[descriptor.id] = descriptor.id == "claude"
                                ? "Configured claude root must be absolute or start with ~"
                                : "Configured codex roots must be a non-empty list of absolute or ~-prefixed paths"
                        } else {
                            resolvedRoots[descriptor.id] = validList[0]
                        }
                    }
                } else if let str = rawValue.asString, let resolved = configuredProviderPath(str, homeDir: home) {
                    resolvedRoots[descriptor.id] = resolved
                } else {
                    invalidReasons[descriptor.id] = "Configured \(descriptor.id) root must be absolute or start with ~"
                }
            } else if descriptor.id == "copilot" {
                var enabledRoots: [String] = []
                if persisted.copilotEditions.stable {
                    enabledRoots.append(copilotDefaults[0])
                }
                if persisted.copilotEditions.insiders, copilotDefaults.count > 1 {
                    enabledRoots.append(copilotDefaults[1])
                }
                if let first = enabledRoots.first {
                    resolvedRoots[descriptor.id] = first
                } else {
                    resolvedRoots[descriptor.id] = descriptor.defaultRoot
                }
            } else if !descriptor.requiresExplicitRoot {
                resolvedRoots[descriptor.id] = descriptor.defaultRoot
            }
        }

        if let deepseekRoot = resolvedRoots["deepseek"],
           let dsbotRoot = resolvedRoots["dsbot"],
           canonicalOrNormalizedPath(deepseekRoot) == canonicalOrNormalizedPath(dsbotRoot)
        {
            invalidReasons["dsbot"] = "DS Bot root resolves to the same directory as DeepSeek Harness (\(deepseekRoot))"
        }

        return catalog.map { descriptor in
            let rootPath = resolvedRoots[descriptor.id] ?? descriptor.defaultRoot
            let sourceStat = statsBySource[descriptor.id] ?? (sessionCount: 0, lastIndexed: "")
            let invalidReason = invalidReasons[descriptor.id] ?? descriptor.rootResolutionReason
            let needsExplicit = descriptor.requiresExplicitRoot || invalidReasons[descriptor.id] != nil
            let exists = pathExists(rootPath)

            let status: String
            let statusText: String
            if needsExplicit {
                status = "error"
                statusText = invalidReason ?? "Select a session folder"
            } else if !exists {
                status = "error"
                statusText = "Folder not found"
            } else if sourceStat.sessionCount == 0 {
                status = "warn"
                statusText = "No sessions found"
            } else {
                status = "ok"
                statusText = "Connected"
            }

            return ProviderStatusSummary(
                id: descriptor.id,
                name: descriptor.name,
                vendor: descriptor.vendor,
                color: descriptor.color,
                rootPath: rootPath,
                status: status,
                statusText: statusText,
                sessionCount: sourceStat.sessionCount,
                lastIndexed: sourceStat.lastIndexed
            )
        }
    }

    private static let builtinDisplayMap: [String: (name: String, color: String)] = {
        let providers = builtinProviders(homeDir: "/tmp", env: [:], platformIsMacOS: true)
        var dict: [String: (name: String, color: String)] = [:]
        for item in providers {
            dict[item.id] = (name: item.name, color: item.color)
        }
        return dict
    }()

    public static func sourceDisplayInfo(for rawSource: String?) -> (id: String, badge: String, color: String) {
        let trimmed = rawSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = trimmed.isEmpty ? "claude" : trimmed
        if let info = builtinDisplayMap[id] {
            return (id: id, badge: info.name, color: info.color)
        }
        return (id: id, badge: id, color: "#64748b")
    }

    public static func resolveObeliskBinary(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        let home = normalizeAbsoluteOrFallbackHome(homeDir)
        if let explicit = env["OBELISK_BIN"],
           !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let expanded = expandTilde(explicit.trimmingCharacters(in: .whitespacesAndNewlines), homeDir: home)
            if isExecutable(expanded) {
                return expanded
            }
        }
        var candidates: [String] = []
        if let pathVar = env["PATH"] {
            for dir in pathVar.split(separator: ":", omittingEmptySubsequences: true) {
                candidates.append(joinPosix(String(dir), "obelisk"))
            }
        }
        candidates.append("/opt/homebrew/bin/obelisk")
        candidates.append("/usr/local/bin/obelisk")
        candidates.append(joinPosix(joinPosix(home, ".local"), "bin/obelisk"))
        for candidate in candidates where isExecutable(candidate) {
            return candidate
        }
        return nil
    }

    // MARK: - POSIX Path Utilities

    internal static func expandTilde(_ value: String, homeDir: String) -> String {
        if value == "~" {
            return homeDir
        }
        if value.hasPrefix("~/") || value.hasPrefix("~\\") {
            let suffix = String(value.dropFirst(2))
            return suffix.isEmpty ? homeDir : joinPosix(homeDir, suffix)
        }
        return value
    }

    internal static func configuredProviderPath(_ rawValue: String, homeDir: String) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = expandTilde(trimmed, homeDir: homeDir)
        guard expanded.hasPrefix("/") else { return nil }
        return canonicalOrNormalizedPath(expanded)
    }

    internal static func canonicalOrNormalizedPath(_ path: String) -> String {
        if let real = resolveRealPath(path) {
            return real
        }
        return normalizePosixPath(path)
    }

    internal static func resolveRealPath(_ path: String) -> String? {
        guard !path.isEmpty else { return nil }
        guard let cPtr = realpath(path, nil) else { return nil }
        defer { free(cPtr) }
        return String(cString: cPtr)
    }

    private static func absoluteEnvPath(
        _ value: String?,
        homeDir: String,
        name: String,
        expandHome: Bool
    ) throws -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let expanded = expandHome ? expandTilde(value, homeDir: homeDir) : value
        guard expanded.hasPrefix("/") else {
            if name == "OBELISK_HOME" {
                throw ObeliskPathError.invalidObeliskHome(value)
            }
            return nil
        }
        return normalizePosixPath(expanded)
    }

    private static func normalizeAbsoluteOrFallbackHome(_ homeDir: String) -> String {
        if homeDir.hasPrefix("/") {
            return normalizePosixPath(homeDir)
        }
        let cwd = FileManager.default.currentDirectoryPath
        return normalizePosixPath(joinPosix(cwd, homeDir))
    }

    internal static func joinPosix(_ base: String, _ component: String) -> String {
        if component.isEmpty { return normalizePosixPath(base) }
        if base == "/" { return normalizePosixPath("/" + component) }
        if base.hasSuffix("/") { return normalizePosixPath(base + component) }
        return normalizePosixPath(base + "/" + component)
    }

    internal static func dirnamePosix(_ path: String) -> String {
        let normalized = normalizePosixPath(path)
        if normalized == "/" { return "/" }
        guard let slashIndex = normalized.lastIndex(of: "/") else { return "." }
        if slashIndex == normalized.startIndex { return "/" }
        return String(normalized[..<slashIndex])
    }

    internal static func normalizePosixPath(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        let rawParts = path.split(separator: "/", omittingEmptySubsequences: true)
        var stack: [Substring] = []
        stack.reserveCapacity(rawParts.count)
        for part in rawParts {
            if part == "." {
                continue
            } else if part == ".." {
                if !stack.isEmpty && stack.last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
            } else {
                stack.append(part)
            }
        }
        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.isEmpty ? "." : stack.joined(separator: "/")
    }
}
