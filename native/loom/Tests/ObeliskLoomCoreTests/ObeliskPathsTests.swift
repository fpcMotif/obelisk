// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import XCTest
import ObeliskLoomCore

final class ObeliskPathsTests: XCTestCase {
    func testObeliskHomeHasHighestPrecedenceAndExpandsLeadingTilde() throws {
        let tildeSubpath = try ObeliskPaths.resolve(
            env: [
                "OBELISK_HOME": "~/portable/obelisk",
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { $0 == "/home/probe/.obelisk" }
        )

        XCTAssertEqual(tildeSubpath.layout, .custom)
        XCTAssertEqual(tildeSubpath.configDir, "/home/probe/portable/obelisk")
        XCTAssertEqual(tildeSubpath.dataDir, "/home/probe/portable/obelisk")
        XCTAssertEqual(tildeSubpath.settingsPath, "/home/probe/portable/obelisk/settings.json")
        XCTAssertEqual(tildeSubpath.dbPath, "/home/probe/portable/obelisk/obelisk.sqlite")
        XCTAssertEqual(tildeSubpath.writerLockPath, "/home/probe/portable/obelisk/writer.lock.sqlite")
        XCTAssertEqual(tildeSubpath.recapDir, "/home/probe/portable/obelisk/recap")
        XCTAssertEqual(tildeSubpath.spotlightExclusionPath, "/home/probe/portable/obelisk/.metadata_never_index")

        let bareTilde = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": "~"],
            homeDir: "/Users/alice",
            pathExists: { _ in false }
        )
        XCTAssertEqual(bareTilde.layout, .custom)
        XCTAssertEqual(bareTilde.configDir, "/Users/alice")
        XCTAssertEqual(bareTilde.dataDir, "/Users/alice")
        XCTAssertEqual(bareTilde.dbPath, "/Users/alice/obelisk.sqlite")

        let absoluteCustom = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": "/Volumes/External/obelisk-store"],
            homeDir: "/Users/alice",
            pathExists: { _ in true }
        )
        XCTAssertEqual(absoluteCustom.layout, .custom)
        XCTAssertEqual(absoluteCustom.dataDir, "/Volumes/External/obelisk-store")
    }

    func testObeliskHomePreservesSignificantWhitespaceAndIgnoresWhitespaceOnlyValue() throws {
        // Matches tests/paths.test.mjs:176-184 verbatim: trailing spaces in directory names are preserved.
        let trailingSpace = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": "/portable/obelisk "],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(trailingSpace.layout, .custom)
        XCTAssertEqual(trailingSpace.dataDir, "/portable/obelisk ")
        XCTAssertEqual(trailingSpace.dbPath, "/portable/obelisk /obelisk.sqlite")

        let xdgTrailingSpace = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config ",
                "XDG_DATA_HOME": "/xdg/data ",
            ],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(xdgTrailingSpace.layout, .xdg)
        XCTAssertEqual(xdgTrailingSpace.configDir, "/xdg/config /obelisk")
        XCTAssertEqual(xdgTrailingSpace.dataDir, "/xdg/data /obelisk")

        // Whitespace-only OBELISK_HOME is treated as unset.
        let whitespaceOnly = try ObeliskPaths.resolve(
            env: [
                "OBELISK_HOME": "   \t\n  ",
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(whitespaceOnly.layout, .xdg)
        XCTAssertEqual(whitespaceOnly.configDir, "/xdg/config/obelisk")
    }

    func testRelativeOrOtherUserTildeObeliskHomeThrowsExactUpstreamMessage() {
        for invalidValue in ["portable/obelisk", "./obelisk", "../obelisk", "~otheruser/obelisk"] {
            XCTAssertThrowsError(
                try ObeliskPaths.resolve(
                    env: ["OBELISK_HOME": invalidValue],
                    homeDir: "/home/probe",
                    pathExists: { _ in false }
                ),
                "Expected relative OBELISK_HOME '\(invalidValue)' to throw"
            ) { error in
                XCTAssertEqual(
                    String(describing: error),
                    "OBELISK_HOME must be an absolute path or begin with ~"
                )
            }
        }
    }

    func testExistingLegacyDirectoryWinsEvenWhenOptInXdgIsEnabled() throws {
        let paths = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "/xdg/config",
                "XDG_DATA_HOME": "/xdg/data",
            ],
            homeDir: "/home/probe",
            pathExists: { $0 == "/home/probe/.obelisk" }
        )

        XCTAssertEqual(paths.layout, .legacy)
        XCTAssertEqual(paths.configDir, "/home/probe/.obelisk")
        XCTAssertEqual(paths.dataDir, "/home/probe/.obelisk")
        XCTAssertEqual(paths.dbPath, "/home/probe/.obelisk/obelisk.sqlite")
    }

    func testXdgRequiresExactStringOneAndIgnoresRelativeOrTildeXdgDirsWithoutThrowing() throws {
        // OBELISK_USE_XDG="true" does NOT enable XDG.
        for nonOneFlag in ["true", "TRUE", "yes", "0", ""] {
            let legacyFallback = try ObeliskPaths.resolve(
                env: [
                    "OBELISK_USE_XDG": nonOneFlag,
                    "XDG_CONFIG_HOME": "/xdg/config",
                    "XDG_DATA_HOME": "/xdg/data",
                ],
                homeDir: "/home/probe",
                pathExists: { _ in false }
            )
            XCTAssertEqual(legacyFallback.layout, .legacy)
            XCTAssertEqual(legacyFallback.configDir, "/home/probe/.obelisk")
            XCTAssertEqual(legacyFallback.dataDir, "/home/probe/.obelisk")
        }

        // Relative or tilde XDG_* paths are ignored without throwing, falling back to ~/.config and ~/.local/share.
        let xdgDefaults = try ObeliskPaths.resolve(
            env: [
                "OBELISK_USE_XDG": "1",
                "XDG_CONFIG_HOME": "relative/config",
                "XDG_DATA_HOME": "~/unexpanded-data",
            ],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        XCTAssertEqual(xdgDefaults.layout, .xdg)
        XCTAssertEqual(xdgDefaults.configDir, "/home/probe/.config/obelisk")
        XCTAssertEqual(xdgDefaults.dataDir, "/home/probe/.local/share/obelisk")
        XCTAssertEqual(xdgDefaults.settingsPath, "/home/probe/.config/obelisk/settings.json")
        XCTAssertEqual(xdgDefaults.dbPath, "/home/probe/.local/share/obelisk/obelisk.sqlite")
    }

    func testWarnLegacyStorageIgnoredAndExplicitDatabasePaths() throws {
        let customPaths = try ObeliskPaths.resolve(
            env: ["OBELISK_HOME": "/portable/obelisk"],
            homeDir: "/home/probe",
            pathExists: { _ in false }
        )
        var warnings: [String] = []
        let warnedPath = ObeliskPaths.warnLegacyStorageIgnored(
            customPaths,
            pathExists: { $0 == customPaths.legacyDbPath },
            warn: { warnings.append($0) }
        )
        XCTAssertEqual(warnedPath, "/home/probe/.claude/obelisk.sqlite")
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("https://github.com/tommy0103/obelisk#advanced-configuration"))

        // Existing legacy directory alone does not trigger Claude DB warning.
        var noWarnings: [String] = []
        XCTAssertNil(
            ObeliskPaths.warnLegacyStorageIgnored(
                customPaths,
                pathExists: { $0 == customPaths.legacyDir },
                warn: { noWarnings.append($0) }
            )
        )
        XCTAssertTrue(noWarnings.isEmpty)

        let explicit = ObeliskPaths.forExplicitDatabase(
            dbPath: "~/custom-db-dir/my.sqlite",
            homeDir: "/Users/dev"
        )
        XCTAssertEqual(explicit.layout, .custom)
        XCTAssertEqual(explicit.dbPath, "/Users/dev/custom-db-dir/my.sqlite")
        XCTAssertEqual(explicit.dataDir, "/Users/dev/custom-db-dir")
        XCTAssertEqual(explicit.writerLockPath, "/Users/dev/custom-db-dir/writer.lock.sqlite")
    }

    func testSettingsJsonParsingAnd17BuiltinProvidersParity() throws {
        let tempDir = try SeededDatabaseFixture.makeTempDirectory(prefix: "obelisk-settings-tests")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingPath = tempDir.appendingPathComponent("missing-settings.json").path
        let missingResult = ObeliskPaths.readPersistedSettings(at: missingPath)
        XCTAssertTrue(missingResult.ok)
        XCTAssertNil(missingResult.error)
        XCTAssertTrue(missingResult.settings.autoRefresh)
        XCTAssertEqual(missingResult.settings.editorScheme, "vscode")
        XCTAssertTrue(missingResult.settings.copilotEditions.stable)
        XCTAssertTrue(missingResult.settings.copilotEditions.insiders)

        // Malformed JSON, non-object root, and array providerRoots must fail with ok == false.
        let badJsonPath = tempDir.appendingPathComponent("bad.json")
        try "{not valid json".write(to: badJsonPath, atomically: true, encoding: .utf8)
        XCTAssertFalse(ObeliskPaths.readPersistedSettings(at: badJsonPath.path).ok)

        let arrayRootPath = tempDir.appendingPathComponent("array-root.json")
        try "[1, 2, 3]".write(to: arrayRootPath, atomically: true, encoding: .utf8)
        let arrayRootRes = ObeliskPaths.readPersistedSettings(at: arrayRootPath.path)
        XCTAssertFalse(arrayRootRes.ok)
        XCTAssertTrue(arrayRootRes.error?.contains("not an object") == true)

        let arrayRootsPath = tempDir.appendingPathComponent("array-provider-roots.json")
        try #"{"providerRoots":["/bad"]}"#.write(to: arrayRootsPath, atomically: true, encoding: .utf8)
        let arrayRootsRes = ObeliskPaths.readPersistedSettings(at: arrayRootsPath.path)
        XCTAssertFalse(arrayRootsRes.ok)
        XCTAssertTrue(arrayRootsRes.error?.contains("providerRoots are not an object") == true)

        // Valid settings with array roots, legacy <id>Dir fallback, editorScheme, copilotEditions, recapDir.
        let validSettingsPath = tempDir.appendingPathComponent("settings.json")
        try """
        {
          "providerRoots": {
            "claude": ["~/custom-claude-a", "/opt/claude-b"],
            "codex": ["~/custom-codex"],
            "deepseek": "/shared/collision-dir",
            "dsbot": "/shared/collision-dir",
            "kimi": "relative-invalid-path"
          },
          "piDir": "~/legacy-pi-sessions",
          "copilotEditions": { "stable": false, "insiders": true },
          "autoRefresh": false,
          "editorScheme": "cursor",
          "recapDir": "~/my-recaps"
        }
        """.write(to: validSettingsPath, atomically: true, encoding: .utf8)

        let validRes = ObeliskPaths.readPersistedSettings(at: validSettingsPath.path)
        XCTAssertTrue(validRes.ok)
        XCTAssertFalse(validRes.settings.autoRefresh)
        XCTAssertEqual(validRes.settings.editorScheme, "cursor")
        XCTAssertFalse(validRes.settings.copilotEditions.stable)
        XCTAssertTrue(validRes.settings.copilotEditions.insiders)
        XCTAssertEqual(validRes.settings.recapDir, "~/my-recaps")

        // Verify all 17 built-in providers on macOS and Linux.
        let macCatalog = ObeliskPaths.builtinProviders(homeDir: "/Users/probe", env: [:], platformIsMacOS: true)
        let linuxCatalog = ObeliskPaths.builtinProviders(homeDir: "/home/probe", env: [:], platformIsMacOS: false)
        XCTAssertEqual(macCatalog.count, 17)
        XCTAssertEqual(linuxCatalog.count, 17)

        let macCopilot = macCatalog.first(where: { $0.id == "copilot" })
        let linuxCopilot = linuxCatalog.first(where: { $0.id == "copilot" })
        XCTAssertEqual(macCopilot?.defaultRoot, "/Users/probe/Library/Application Support/Code/User")
        XCTAssertEqual(linuxCopilot?.defaultRoot, "/home/probe/.config/Code/User")

        let macKiro = macCatalog.first(where: { $0.id == "kiro" })
        let linuxKiro = linuxCatalog.first(where: { $0.id == "kiro" })
        XCTAssertEqual(macKiro?.defaultRoot, "/Users/probe/Library/Application Support/kiro-cli/data.sqlite3")
        XCTAssertEqual(linuxKiro?.defaultRoot, "/home/probe/.local/share/kiro-cli/data.sqlite3")

        // Resolve provider statuses: ok vs warn vs error + insiders selection + dsbot collision.
        let probePaths = ObeliskPaths(
            layout: .legacy,
            homeDir: "/Users/probe",
            configDir: tempDir.path,
            dataDir: tempDir.path,
            settingsPath: validSettingsPath.path,
            dbPath: tempDir.appendingPathComponent("obelisk.sqlite").path,
            writerLockPath: tempDir.appendingPathComponent("writer.lock.sqlite").path,
            recapDir: tempDir.appendingPathComponent("recap").path,
            legacyDir: "/Users/probe/.obelisk",
            legacyDbPath: "/Users/probe/.claude/obelisk.sqlite"
        )
        let existingPaths: Set<String> = [
            "/Users/probe/custom-claude-a",
            "/Users/probe/legacy-pi-sessions",
            "/Users/probe/Library/Application Support/Code - Insiders/User",
            "/shared/collision-dir",
        ]
        let statuses = ObeliskPaths.resolveProviderStatuses(
            paths: probePaths,
            settingsResult: validRes,
            statsBySource: ["claude": (sessionCount: 5, lastIndexed: "2026-12-17T10:00:00.000Z")],
            env: [:],
            platformIsMacOS: true,
            pathExists: { existingPaths.contains($0) }
        )
        XCTAssertEqual(statuses.count, 17)

        let claudeStatus = try XCTUnwrap(statuses.first(where: { $0.id == "claude" }))
        XCTAssertEqual(claudeStatus.rootPath, "/Users/probe/custom-claude-a")
        XCTAssertEqual(claudeStatus.status, "ok")
        XCTAssertEqual(claudeStatus.statusText, "Connected")
        XCTAssertEqual(claudeStatus.sessionCount, 5)

        let piStatus = try XCTUnwrap(statuses.first(where: { $0.id == "pi" }))
        XCTAssertEqual(piStatus.rootPath, "/Users/probe/legacy-pi-sessions")
        XCTAssertEqual(piStatus.status, "warn")
        XCTAssertEqual(piStatus.statusText, "No sessions found")

        let copilotStatus = try XCTUnwrap(statuses.first(where: { $0.id == "copilot" }))
        XCTAssertEqual(copilotStatus.rootPath, "/Users/probe/Library/Application Support/Code - Insiders/User")
        XCTAssertEqual(copilotStatus.status, "warn")

        let kimiStatus = try XCTUnwrap(statuses.first(where: { $0.id == "kimi" }))
        XCTAssertEqual(kimiStatus.status, "error")
        XCTAssertTrue(kimiStatus.statusText.contains("must be absolute or start with ~"))

        let dsbotStatus = try XCTUnwrap(statuses.first(where: { $0.id == "dsbot" }))
        XCTAssertEqual(dsbotStatus.status, "error")
        XCTAssertTrue(dsbotStatus.statusText.contains("same directory as DeepSeek Harness"))
    }

    func testBridgeValueJsonRoundTripAndNonFiniteRejection() throws {
        let original: BridgeValue = .record([
            "flag": .bool(true),
            "count": .int(42),
            "ratio": .double(3.5),
            "title": .string("Obelisk"),
            "empty": .null,
            "items": .list([.string("a"), .int(2)]),
        ])
        let encoded = try original.toJSONData(prettyPrinted: false)
        let decoded = try BridgeValue.fromJSONData(encoded)
        XCTAssertEqual(decoded["flag"]?.asBool, true)
        XCTAssertEqual(decoded["count"]?.asInt, 42)
        XCTAssertEqual(decoded["ratio"]?.asDouble, 3.5)
        XCTAssertEqual(decoded["title"]?.asString, "Obelisk")
        XCTAssertEqual(decoded["empty"], .null)
        XCTAssertEqual(decoded["items"]?.asList?.count, 2)

        XCTAssertThrowsError(try BridgeValue.double(.nan).toJSONData())
        XCTAssertThrowsError(try BridgeValue.double(.infinity).toJSONData())
    }
}
