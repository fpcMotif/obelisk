// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ObeliskBuildRunner {
    private static func isExecutableFile(_ path: String) -> Bool {
        guard ObeliskPaths.isRegularFile(path) else { return false }
        return access(path, X_OK) == 0
    }

    /// Resolves the `obelisk` CLI executable across explicit override, `PATH`,
    /// Homebrew, `/usr/local/bin`, npm/pnpm/volta/nix, and nvm/fnm Node bins.
    public static func resolveObeliskExecutable(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil
    ) -> String? {
        let home = ObeliskPaths.normalizePosixPath(
            homeDir ?? ObeliskPaths.defaultHomeDirectory(env: env)
        )

        if let explicit = env["OBELISK_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            let expanded = ObeliskPaths.expandTilde(explicit, homeDir: home)
            if isExecutableFile(expanded) {
                return expanded
            }
            return nil
        }

        var candidateDirs: [String] = []
        if let pathVar = env["PATH"], !pathVar.isEmpty {
            for entry in pathVar.split(separator: ":") where !entry.isEmpty {
                candidateDirs.append(ObeliskPaths.expandTilde(String(entry), homeDir: home))
            }
        }

        candidateDirs.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            ObeliskPaths.joinPosixPath(home, ".npm-global", "bin"),
            ObeliskPaths.joinPosixPath(home, ".local", "bin"),
            ObeliskPaths.joinPosixPath(home, ".volta", "bin"),
            ObeliskPaths.joinPosixPath(home, ".nix-profile", "bin"),
        ])

        if let user = env["USER"], !user.isEmpty {
            candidateDirs.append("/etc/profiles/per-user/\(user)/bin")
        }
        candidateDirs.append("/run/current-system/sw/bin")

        // Check nvm & fnm versioned Node directories (descending so newest Node wins).
        let nvmRoot = ObeliskPaths.joinPosixPath(home, ".nvm", "versions", "node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot) {
            for ver in versions.sorted().reversed() {
                candidateDirs.append(ObeliskPaths.joinPosixPath(nvmRoot, ver, "bin"))
            }
        }

        let fnmRoot = ObeliskPaths.joinPosixPath(
            home,
            "Library",
            "Application Support",
            "fnm",
            "node-versions"
        )
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: fnmRoot) {
            for ver in versions.sorted().reversed() {
                candidateDirs.append(ObeliskPaths.joinPosixPath(fnmRoot, ver, "installation", "bin"))
            }
        }

        var seen = Set<String>()
        for dir in candidateDirs {
            guard seen.insert(dir).inserted else { continue }
            let bin = ObeliskPaths.joinPosixPath(dir, "obelisk")
            if isExecutableFile(bin) {
                return bin
            }
        }
        return nil
    }

    /// Builds child environment prepending `dirname(obelisk)` and standard
    /// macOS bin paths to `PATH` so `#!/usr/bin/env node` succeeds from Finder.
    public static func makeChildEnvironment(
        executablePath: String,
        baseEnv: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil
    ) -> [String: String] {
        var childEnv = baseEnv
        let home = ObeliskPaths.normalizePosixPath(
            homeDir ?? ObeliskPaths.defaultHomeDirectory(env: baseEnv)
        )
        childEnv["HOME"] = home

        let execDir = (executablePath as NSString).deletingLastPathComponent
        var pathParts: [String] = []
        for prefix in [execDir, "/opt/homebrew/bin", "/usr/local/bin", ObeliskPaths.joinPosixPath(home, ".volta", "bin")]
        where !prefix.isEmpty && !pathParts.contains(prefix) {
            pathParts.append(prefix)
        }
        if let existing = baseEnv["PATH"], !existing.isEmpty {
            for entry in existing.split(separator: ":") {
                let s = String(entry)
                if !s.isEmpty && !pathParts.contains(s) {
                    pathParts.append(s)
                }
            }
        } else {
            for fallback in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] where !pathParts.contains(fallback) {
                pathParts.append(fallback)
            }
        }
        childEnv["PATH"] = pathParts.joined(separator: ":")
        return childEnv
    }

    /// Parses the JSON stdout envelope emitted by `obelisk --build`
    /// (`{"ok":true,"db":"..."}` or `{"error":"..."}`).
    public static func parseBuildOutput(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        durationMs: Int
    ) -> BuildResult {
        let trimmedOut = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)

        // Try whole stdout first, then individual lines from bottom up.
        var jsonCandidates: [String] = []
        if trimmedOut.hasPrefix("{") {
            jsonCandidates.append(trimmedOut)
        }
        for line in trimmedOut.split(whereSeparator: \.isNewline).reversed() {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("{") && s.hasSuffix("}") && !jsonCandidates.contains(s) {
                jsonCandidates.append(s)
            }
        }

        for candidate in jsonCandidates {
            if let data = candidate.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                if let errorMsg = obj["error"] as? String, !errorMsg.isEmpty {
                    return BuildResult(
                        ok: false,
                        db: nil,
                        error: errorMsg,
                        duration_ms: durationMs
                    )
                }
                if exitCode == 0, (obj["ok"] as? Bool) == true {
                    return BuildResult(
                        ok: true,
                        db: obj["db"] as? String,
                        error: nil,
                        duration_ms: durationMs
                    )
                }
            }
        }

        if exitCode == 0 {
            return BuildResult(
                ok: true,
                db: nil,
                error: nil,
                duration_ms: durationMs
            )
        }

        let fallbackError: String
        if !trimmedErr.isEmpty {
            fallbackError = trimmedErr
        } else if !trimmedOut.isEmpty {
            fallbackError = trimmedOut
        } else {
            fallbackError = "obelisk --build exited with code \(exitCode)"
        }
        return BuildResult(
            ok: false,
            db: nil,
            error: fallbackError,
            duration_ms: durationMs
        )
    }

    /// Runs `obelisk --build` asynchronously off the main thread, draining both
    /// `stdout` and `stderr` pipes concurrently before `waitUntilExit()` so 64 KB
    /// pipe output can never deadlock.
    public static func runBuild(
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil,
        arguments: [String] = ["--build"]
    ) async -> BuildResult {
        let clock = ContinuousClock()
        let started = clock.now

        guard let executable = resolveObeliskExecutable(env: env, homeDir: homeDir) else {
            let elapsed = elapsedMilliseconds(from: started, clock: clock)
            return BuildResult(
                ok: false,
                db: nil,
                error: "Could not locate 'obelisk' CLI executable. Install @obelisk-apps/cli or set OBELISK_CLI_PATH.",
                duration_ms: elapsed
            )
        }

        let childEnv = makeChildEnvironment(
            executablePath: executable,
            baseEnv: env,
            homeDir: homeDir
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = childEnv

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let processBox = SendableRef(process)
        let stdoutBox = SendableRef(stdoutPipe.fileHandleForReading)
        let stderrBox = SendableRef(stderrPipe.fileHandleForReading)

        return await withTaskCancellationHandler {
            do {
                try processBox.value.run()
            } catch {
                let elapsed = elapsedMilliseconds(from: started, clock: clock)
                return BuildResult(
                    ok: false,
                    db: nil,
                    error: "Failed to launch obelisk CLI at \(executable): \(error.localizedDescription)",
                    duration_ms: elapsed
                )
            }

            async let stdoutData = Task.detached(priority: .userInitiated) {
                (try? stdoutBox.value.readToEnd()) ?? Data()
            }.value
            async let stderrData = Task.detached(priority: .userInitiated) {
                (try? stderrBox.value.readToEnd()) ?? Data()
            }.value

            let (outBytes, errBytes) = await (stdoutData, stderrData)
            await Task.detached(priority: .userInitiated) {
                processBox.value.waitUntilExit()
            }.value

            let elapsed = elapsedMilliseconds(from: started, clock: clock)
            let outString = String(decoding: outBytes, as: UTF8.self)
            let errString = String(decoding: errBytes, as: UTF8.self)
            return parseBuildOutput(
                exitCode: processBox.value.terminationStatus,
                stdout: outString,
                stderr: errString,
                durationMs: elapsed
            )
        } onCancel: {
            if processBox.value.isRunning {
                processBox.value.terminate()
            }
        }
    }

    private struct SendableRef<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private static func elapsedMilliseconds(from start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let duration = start.duration(to: clock.now)
        let components = duration.components
        let ms = Int(components.seconds * 1_000) + Int(components.attoseconds / 1_000_000_000_000_000)
        return max(0, ms)
    }
}
