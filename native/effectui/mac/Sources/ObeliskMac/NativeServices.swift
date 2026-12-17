// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#if os(macOS)
import AppKit
import EffectSwiftUI
import Foundation
import ObeliskSQLiteCore

@MainActor
public enum ObeliskNativeServices {
    /// Registers all 12 canonical `OBELISK_SERVICE_NAMES` handlers for `EffectSwiftUISurface`.
    ///
    /// Security invariants:
    /// - `Obelisk.RevealPath` calls `NSWorkspace.shared.activateFileViewerSelecting([fileURL])`
    ///   (NEVER `NSWorkspace.shared.open(fileURL)` on raw files or directories).
    /// - `Obelisk.OpenFileRef` calls `NSWorkspace.shared.open(editorURL)` ONLY on validated
    ///   allowlisted editor URL schemes (`vscode`, `vscode-insiders`, `cursor`, `windsurf`, `zed`)
    ///   resolved strictly inside per-session or per-memory project roots via `realpath` + `isRegularFile`.
    public static func makeAll(
        sqliteActor: ObeliskSQLiteActor,
        watcher: FSEventsWatcher,
        env: [String: String] = ProcessInfo.processInfo.environment,
        homeDir: String? = nil,
        activateFinderViewer: @escaping @MainActor ([URL]) -> Void = { urls in
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        },
        openEditorURL: @escaping @MainActor (URL) -> Bool = { url in
            NSWorkspace.shared.open(url)
        },
        onServiceCall: (@MainActor (String) -> Void)? = nil
    ) -> [NativeServiceRegistration] {
        [
            NativeServiceRegistration(name: ObeliskServiceNames.getBootstrap) { (_: EmptyServiceInput) in
                onServiceCall?(ObeliskServiceNames.getBootstrap)
                return try await sqliteActor.getBootstrap()
            },
            NativeServiceRegistration(name: ObeliskServiceNames.queryCatalogue) { (input: CatalogueInput) in
                onServiceCall?(ObeliskServiceNames.queryCatalogue)
                return try await sqliteActor.queryCatalogue(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.queryFacets) { (input: FacetsInput) in
                onServiceCall?(ObeliskServiceNames.queryFacets)
                return try await sqliteActor.queryFacets(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.querySessionRows) { (input: SessionRowsInput) in
                onServiceCall?(ObeliskServiceNames.querySessionRows)
                return try await sqliteActor.querySessionRows(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.querySubagentRows) { (input: SubagentRowsInput) in
                onServiceCall?(ObeliskServiceNames.querySubagentRows)
                return try await sqliteActor.querySubagentRows(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.queryMemories) { (input: MemoriesInput) in
                onServiceCall?(ObeliskServiceNames.queryMemories)
                return try await sqliteActor.queryMemories(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.readMemoryBody) { (input: MemoryBodyInput) in
                onServiceCall?(ObeliskServiceNames.readMemoryBody)
                return try await sqliteActor.readMemoryBody(input)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.waitDatabaseChange) { (input: WaitDatabaseChangeInput) in
                onServiceCall?(ObeliskServiceNames.waitDatabaseChange)
                return try await watcher.wait(sinceRevision: input.sinceRevision)
            },
            NativeServiceRegistration(name: ObeliskServiceNames.revealPath) { (input: RevealPathInput) in
                onServiceCall?(ObeliskServiceNames.revealPath)
                do {
                    let resolvedPath = try await sqliteActor.resolveRevealTarget(input)
                    let fileURL = URL(fileURLWithPath: resolvedPath)
                    activateFinderViewer([fileURL])
                    return ActionResult(ok: true, message: resolvedPath, error: nil)
                } catch {
                    return ActionResult(ok: false, message: nil, error: error.localizedDescription)
                }
            },
            NativeServiceRegistration(name: ObeliskServiceNames.openFileRef) { (input: OpenFileRefInput) in
                onServiceCall?(ObeliskServiceNames.openFileRef)
                do {
                    let editorURL = try await sqliteActor.resolveOpenFileEditorURL(input)
                    guard let scheme = editorURL.scheme, EditorScheme(rawValue: scheme) != nil else {
                        return ActionResult(
                            ok: false,
                            message: nil,
                            error: "Blocked non-editor URL scheme: \(editorURL.scheme ?? "nil")"
                        )
                    }
                    let didOpen = openEditorURL(editorURL)
                    if didOpen {
                        return ActionResult(ok: true, message: editorURL.absoluteString, error: nil)
                    }
                    return ActionResult(
                        ok: false,
                        message: nil,
                        error: "macOS could not open \(scheme):// URL. Verify that \(scheme) is installed."
                    )
                } catch {
                    return ActionResult(ok: false, message: nil, error: error.localizedDescription)
                }
            },
            NativeServiceRegistration(name: ObeliskServiceNames.runBuild) { (_: EmptyServiceInput) in
                onServiceCall?(ObeliskServiceNames.runBuild)
                let result = await ObeliskBuildRunner.runBuild(env: env, homeDir: homeDir)
                if result.ok {
                    await sqliteActor.invalidateConnection()
                    watcher.bumpRevision()
                }
                return result
            },
            NativeServiceRegistration(name: ObeliskServiceNames.setSpotlightExcluded) { (input: SpotlightInput) in
                onServiceCall?(ObeliskServiceNames.setSpotlightExcluded)
                return await sqliteActor.setSpotlightExcluded(input)
            },
        ]
    }
}
#endif
