// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ObeliskPathError: Error, LocalizedError, Sendable, Equatable {
    case invalidObeliskHome(String)
    case targetNotAllowed(String)
    case targetNotFound(String)
    case invalidEditorURL(String)

    public var errorDescription: String? {
        switch self {
        case .invalidObeliskHome(let message),
             .targetNotAllowed(let message),
             .targetNotFound(let message),
             .invalidEditorURL(let message):
            return message
        }
    }
}

public struct ObeliskResolvedPaths: Sendable, Equatable {
    public let layout: StorageLayout
    public let configDir: String
    public let dataDir: String
    public let settingsPath: String
    public let dbPath: String
    public let writerLockPath: String
    public let recapDir: String
    public let legacyDir: String
    public let legacyDbPath: String

    public init(
        layout: StorageLayout,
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
        self.configDir = configDir
        self.dataDir = dataDir
        self.settingsPath = settingsPath
        self.dbPath = dbPath
        self.writerLockPath = writerLockPath
        self.recapDir = recapDir
        self.legacyDir = legacyDir
        self.legacyDbPath = legacyDbPath
    }
}

public struct ObeliskSettingsReadResult: Sendable, Equatable {
    public let editorScheme: EditorScheme
    public let error: String?

    public init(editorScheme: EditorScheme, error: String?) {
        self.editorScheme = editorScheme
        self.error = error
    }
}

public struct PosixFileIdentity: Sendable, Equatable {
    public let dev: UInt64
    public let ino: UInt64
    public let size: Int64
    public let isRegularFile: Bool
    public let isDirectory: Bool
}

public enum ObeliskPaths {
    /// Normalizes an absolute POSIX path lexically without stripping whitespace
    /// inside directory names or expanding `~`.
    public static func normalizePosixPath(_ raw: String, relativeTo base: String? = nil) -> String {
        let combined: String
        if raw.hasPrefix("/") {
            combined = raw
        } else if let base, base.hasPrefix("/") {
            combined = base + "/" + raw
        } else {
            combined = "/" + raw
        }

        var stack: [String] = []
        let parts = combined.split(separator: "/", omittingEmptySubsequences: true)
        for part in parts {
            if part == "." {
                continue
            } else if part == ".." {
                if !stack.isEmpty {
                    stack.removeLast()
                }
            } else {
                stack.append(String(part))
            }
        }
        return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
    }

    public static func joinPosixPath(_ base: String, _ components: String...) -> String {
        var acc = base
        for component in components {
            if component.isEmpty { continue }
            if acc.hasSuffix("/") {
                acc += component
            } else {
                acc += "/" + component
            }
        }
        return normalizePosixPath(acc)
    }

    public static func expandTilde(_ value: String, homeDir: String) -> String {
        if value == "~" {
            return homeDir
        }
        if value.hasPrefix("~/") || value.hasPrefix("~\\") {
            let suffix = String(value.dropFirst(2))
            return joinPosixPath(homeDir, suffix)
        }
        return value
    }

    private static func absoluteEnvPath(
        _ value: String?,
        homeDir: String,
        name: String,
        expandHome: Bool = false
    ) throws -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let expanded = expandHome ? expandTilde(value, homeDir: homeDir) : value
        guard expanded.hasPrefix("/") else {
            if name == "OBELISK_HOME" {
                throw ObeliskPathError.invalidObeliskHome(
                    "OBELISK_HOME must be an absolute path or begin with ~"
                )
            }
            return nil
        }
        return normalizePosixPath(expanded)
    }

    public static func defaultHomeDirectory(env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let envHome = env["HOME"], envHome.hasPrefix("/") {
            return normalizePosixPath(envHome)
        }
        return normalizePosixPath(FileManager.default.homeDirectoryForCurrentUser.path)
    }

    /// Resolves Obelisk storage paths with exact `packages/core/src/paths.ts` precedence:
    /// 1) `OBELISK_HOME` (`custom`)
    /// 2) existing `~/.obelisk` (`legacy`, wins over `OBELISK_USE_XDG=1`)
    /// 3) `OBELISK_USE_XDG == "1"` (`xdg`)
    /// 4) default `~/.obelisk` (`legacy`)
    public static func resolve(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil,
        pathExists: (String) -> Bool = { posixPathExists($0) }
    ) throws -> ObeliskResolvedPaths {
        let resolvedHome = normalizePosixPath(homeDir ?? defaultHomeDirectory(env: env))
        let legacyDir = joinPosixPath(resolvedHome, ".obelisk")
        let legacyDbPath = joinPosixPath(resolvedHome, ".claude", "obelisk.sqlite")
        let configuredHome = try absoluteEnvPath(
            env["OBELISK_HOME"],
            homeDir: resolvedHome,
            name: "OBELISK_HOME",
            expandHome: true
        )

        let layout: StorageLayout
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
                homeDir: resolvedHome,
                name: "XDG_CONFIG_HOME",
                expandHome: false
            )) ?? joinPosixPath(resolvedHome, ".config")
            let xdgData = (try? absoluteEnvPath(
                env["XDG_DATA_HOME"],
                homeDir: resolvedHome,
                name: "XDG_DATA_HOME",
                expandHome: false
            )) ?? joinPosixPath(resolvedHome, ".local", "share")
            configDir = joinPosixPath(xdgConfig, "obelisk")
            dataDir = joinPosixPath(xdgData, "obelisk")
        } else {
            layout = .legacy
            configDir = legacyDir
            dataDir = legacyDir
        }

        return ObeliskResolvedPaths(
            layout: layout,
            configDir: configDir,
            dataDir: dataDir,
            settingsPath: joinPosixPath(configDir, "settings.json"),
            dbPath: joinPosixPath(dataDir, "obelisk.sqlite"),
            writerLockPath: joinPosixPath(dataDir, "writer.lock.sqlite"),
            recapDir: joinPosixPath(dataDir, "recap"),
            legacyDir: legacyDir,
            legacyDbPath: legacyDbPath
        )
    }

    // MARK: - POSIX Filesystem Helpers

    public static func posixStat(_ path: String) -> PosixFileIdentity? {
        var st = stat()
        guard stat(path, &st) == 0 else {
            return nil
        }
        let mode = st.st_mode & S_IFMT
        return PosixFileIdentity(
            dev: UInt64(st.st_dev),
            ino: UInt64(st.st_ino),
            size: Int64(st.st_size),
            isRegularFile: mode == S_IFREG,
            isDirectory: mode == S_IFDIR
        )
    }

    public static func posixPathExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 || stat(path, &st) == 0
    }

    public static func isRegularFile(_ path: String) -> Bool {
        posixStat(path)?.isRegularFile == true
    }

    public static func isDirectory(_ path: String) -> Bool {
        posixStat(path)?.isDirectory == true
    }

    public static func posixRealpath(_ path: String) -> String? {
        guard let resolvedPtr = realpath(path, nil) else {
            return nil
        }
        defer { free(resolvedPtr) }
        return String(cString: resolvedPtr)
    }

    private static func posixErrorMessage(_ code: Int32) -> String {
        if let cStr = strerror(code) {
            return String(cString: cStr)
        }
        return "POSIX error \(code)"
    }

    // MARK: - Spotlight `.metadata_never_index`

    public static func spotlightMarkerPath(dataDir: String) -> String {
        joinPosixPath(dataDir, ".metadata_never_index")
    }

    public static func isSpotlightExcluded(dataDir: String) -> Bool {
        posixPathExists(spotlightMarkerPath(dataDir: dataDir))
    }

    public static func setSpotlightExcluded(_ excluded: Bool, dataDir: String) -> SpotlightResult {
        let markerPath = spotlightMarkerPath(dataDir: dataDir)
        if excluded {
            if posixPathExists(markerPath) {
                return SpotlightResult(excluded: true, marker_path: markerPath, error: nil)
            }
            do {
                try FileManager.default.createDirectory(
                    atPath: dataDir,
                    withIntermediateDirectories: true
                )
                try Data().write(to: URL(fileURLWithPath: markerPath), options: .atomic)
                return SpotlightResult(
                    excluded: posixPathExists(markerPath),
                    marker_path: markerPath,
                    error: nil
                )
            } catch {
                return SpotlightResult(
                    excluded: posixPathExists(markerPath),
                    marker_path: markerPath,
                    error: error.localizedDescription
                )
            }
        } else {
            if !posixPathExists(markerPath) {
                return SpotlightResult(excluded: false, marker_path: markerPath, error: nil)
            }
            if unlink(markerPath) == 0 || errno == ENOENT {
                return SpotlightResult(excluded: false, marker_path: markerPath, error: nil)
            }
            let errText = posixErrorMessage(errno)
            return SpotlightResult(
                excluded: posixPathExists(markerPath),
                marker_path: markerPath,
                error: errText
            )
        }
    }

    // MARK: - Settings Reader (`<configDir>/settings.json`)

    /// Reads `<configDir>/settings.json`. Only `ENOENT` returns default settings
    /// with `error == nil`; permission denials, non-object JSON, or corrupt files
    /// surface `error` matching `packages/core/src/provider-settings.ts`.
    public static func readSettings(settingsPath: String) -> ObeliskSettingsReadResult {
        let fd = open(settingsPath, O_RDONLY)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return ObeliskSettingsReadResult(editorScheme: .vscode, error: nil)
            }
            return ObeliskSettingsReadResult(
                editorScheme: .vscode,
                error: "Unable to read Obelisk settings at \(settingsPath): \(posixErrorMessage(err))"
            )
        }
        defer { _ = close(fd) }

        var st = stat()
        if fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
            return ObeliskSettingsReadResult(
                editorScheme: .vscode,
                error: "Unable to read Obelisk settings at \(settingsPath): Is a directory"
            )
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = chunk.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return 0 }
                return read(fd, base, rawBuf.count)
            }
            if count > 0 {
                buffer.append(chunk, count: count)
            } else if count == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                return ObeliskSettingsReadResult(
                    editorScheme: .vscode,
                    error: "Unable to read Obelisk settings at \(settingsPath): \(posixErrorMessage(err))"
                )
            }
        }

        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: buffer, options: [.fragmentsAllowed])
        } catch {
            return ObeliskSettingsReadResult(
                editorScheme: .vscode,
                error: "Unable to read Obelisk settings at \(settingsPath): \(error.localizedDescription)"
            )
        }

        guard let dict = parsed as? [String: Any] else {
            return ObeliskSettingsReadResult(
                editorScheme: .vscode,
                error: "Obelisk settings are not an object: \(settingsPath)"
            )
        }

        if let providerRoots = dict["providerRoots"], !(providerRoots is NSNull) {
            guard providerRoots is [String: Any] else {
                return ObeliskSettingsReadResult(
                    editorScheme: .vscode,
                    error: "Obelisk providerRoots are not an object: \(settingsPath)"
                )
            }
        }

        let scheme: EditorScheme
        if let rawScheme = dict["editorScheme"] as? String {
            if let valid = EditorScheme(rawValue: rawScheme) {
                scheme = valid
            } else {
                return ObeliskSettingsReadResult(
                    editorScheme: .vscode,
                    error: "Unsupported editorScheme '\(rawScheme)' in \(settingsPath)"
                )
            }
        } else if let rawVal = dict["editorScheme"], !(rawVal is NSNull) {
            return ObeliskSettingsReadResult(
                editorScheme: .vscode,
                error: "Obelisk editorScheme is not a string: \(settingsPath)"
            )
        } else {
            scheme = .vscode
        }

        return ObeliskSettingsReadResult(editorScheme: scheme, error: nil)
    }

    // MARK: - Root Containment, File Reference & Editor URL Resolution

    public static func normalizeRoots(_ roots: [String?]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for candidate in roots {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, candidate.hasPrefix("/") else { continue }
            let norm = normalizePosixPath(candidate)
            if seen.insert(norm).inserted {
                ordered.append(norm)
            }
        }
        return ordered
    }

    public static func isWithinRoot(_ candidate: String, root: String) -> Bool {
        if root == "/" {
            return candidate.hasPrefix("/")
        }
        return candidate == root || candidate.hasPrefix(root + "/")
    }

    public static func isWithinRoots(_ candidate: String, roots: [String]) -> Bool {
        roots.contains { isWithinRoot(candidate, root: $0) }
    }

    /// Resolves a transcript file reference strictly inside `roots` (lexical +
    /// `realpath` containment + `isRegularFile`), blocking symlink escapes,
    /// directories, and `.app` bundles.
    public static func resolveFileReference(
        rawPath: String,
        roots: [String?]
    ) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lexicalRoots = normalizeRoots(roots)
        guard !lexicalRoots.isEmpty else { return nil }
        let realRoots = Array(Set(lexicalRoots.map { posixRealpath($0) ?? $0 }))

        var candidates: [String] = []
        var seenCandidates = Set<String>()
        if trimmed.hasPrefix("/") {
            let abs = normalizePosixPath(trimmed)
            if seenCandidates.insert(abs).inserted {
                candidates.append(abs)
            }
        }
        for root in lexicalRoots {
            let rel = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
            let joined = joinPosixPath(root, rel)
            if seenCandidates.insert(joined).inserted {
                candidates.append(joined)
            }
        }

        for candidate in candidates {
            guard isWithinRoots(candidate, roots: lexicalRoots) else { continue }
            guard let real = posixRealpath(candidate) else { continue }
            guard isWithinRoots(real, roots: realRoots) else { continue }
            guard isRegularFile(real) else { continue }
            return real
        }
        return nil
    }

    /// Extracts `<projectRoot>` from `<projectRoot>/.obelisk/memories/...` when present.
    public static func conventionalMemoryProjectRoot(memoryFilePath: String) -> String? {
        guard memoryFilePath.hasPrefix("/") else { return nil }
        let normalized = normalizePosixPath(memoryFilePath)
        var current = (normalized as NSString).deletingLastPathComponent
        while !current.isEmpty && current != "/" {
            let base = (current as NSString).lastPathComponent
            let parent = (current as NSString).deletingLastPathComponent
            if base == "memories" && (parent as NSString).lastPathComponent == ".obelisk" {
                let root = (parent as NSString).deletingLastPathComponent
                return root.isEmpty ? "/" : root
            }
            if parent == current { break }
            current = parent
        }
        return nil
    }

    /// Splits optional `#L42` or `:42` line suffix from a relative memory markdown href.
    public static func splitRelativeMemoryHref(_ rawHref: String) -> (path: String, line: Int?)? {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var target = trimmed
        var parsedLine: Int?

        if let hashRange = target.range(of: "#L", options: .backwards) {
            let lineStr = String(target[hashRange.upperBound...])
            if let num = Int(lineStr), num > 0 {
                parsedLine = num
                target = String(target[..<hashRange.lowerBound])
            }
        } else if let colonIdx = target.lastIndex(of: ":") {
            let suffix = String(target[target.index(after: colonIdx)...])
            if let num = Int(suffix), num > 0 {
                parsedLine = num
                target = String(target[..<colonIdx])
            }
        }

        let decoded = target.removingPercentEncoding ?? target
        guard !decoded.isEmpty,
              !decoded.contains("\\"),
              !decoded.contains(":"),
              !decoded.hasPrefix("/"),
              !decoded.split(separator: "/", omittingEmptySubsequences: false).contains("")
        else {
            return nil
        }

        return (decoded, parsedLine)
    }

    /// Builds an allowlisted editor deep-link URL (`vscode://file/...:line:col`).
    public static func buildEditorURL(
        scheme: EditorScheme,
        filePath: String,
        line: Int? = nil,
        column: Int? = nil
    ) throws -> URL {
        guard filePath.hasPrefix("/") else {
            throw ObeliskPathError.invalidEditorURL("Editor target must be an absolute path: \(filePath)")
        }
        let fileURL = URL(fileURLWithPath: filePath, isDirectory: false)
        guard let components = URLComponents(url: fileURL, resolvingAgainstBaseURL: false),
              !components.percentEncodedPath.isEmpty
        else {
            throw ObeliskPathError.invalidEditorURL("Unable to encode editor file path: \(filePath)")
        }

        var urlString = "\(scheme.rawValue)://file\(components.percentEncodedPath)"
        if let line, line > 0 {
            urlString += ":\(line)"
            if let column, column > 0 {
                urlString += ":\(column)"
            }
        }

        guard let editorURL = URL(string: urlString),
              editorURL.scheme == scheme.rawValue
        else {
            throw ObeliskPathError.invalidEditorURL("Invalid editor URL: \(urlString)")
        }
        return editorURL
    }
}
