// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
import ObeliskLoomCore

#if os(macOS)
import AppKit
import Darwin
@preconcurrency import LoomCompiler
@preconcurrency import LoomCore
@preconcurrency import LoomUI
#endif

// MARK: - Portable Bundled Loom Resource & Manifest Verification

struct LoomManifestFunction: Codable, Equatable, Sendable {
    let name: String
    let parameters: [String]
    let optional: Int
    let kind: String
    let access: String
    let summary: String
}

struct LoomManifestDocument: Codable, Equatable, Sendable {
    let name: String
    let summary: String
    let functions: [LoomManifestFunction]
}

struct LoomBundleVerificationReport: Codable, Equatable, Sendable {
    let ok: Bool
    let loomDirectory: String
    let appLoomPath: String
    let manifestPath: String
    let appLoomBytes: Int
    let libraryName: String
    let functionCount: Int
    let compiledNodeCount: Int?
}

enum LoomBundleVerificationError: Error, CustomStringConvertible, LocalizedError, Sendable, Equatable {
    case missingLoomDirectory
    case missingResourceFile(String)
    case unreadableUTF8(String)
    case emptyLoomSource(String)
    case invalidManifest(String)
    case contractMismatch(String)
    case compileFailed(String)

    var description: String {
        switch self {
        case .missingLoomDirectory:
            return "Bundled 'Loom' resource directory not found in Bundle.module"
        case let .missingResourceFile(path):
            return "Required bundled Loom resource missing at \(path)"
        case let .unreadableUTF8(path):
            return "Bundled Loom resource is not valid UTF-8: \(path)"
        case let .emptyLoomSource(path):
            return "Bundled Loom screen source is empty: \(path)"
        case let .invalidManifest(reason):
            return "Invalid obelisk.library.json manifest: \(reason)"
        case let .contractMismatch(reason):
            return "Host library manifest mismatch: \(reason)"
        case let .compileFailed(reason):
            return "LoomCompiler failed to compile bundled app.loom: \(reason)"
        }
    }

    var errorDescription: String? {
        description
    }
}

enum LoomBundleVerifier {
    static func locateBundledLoomDirectory() throws -> URL {
        guard let url = Bundle.module.url(forResource: "Loom", withExtension: nil) else {
            throw LoomBundleVerificationError.missingLoomDirectory
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw LoomBundleVerificationError.missingLoomDirectory
        }
        return url
    }

    static func verify() throws -> LoomBundleVerificationReport {
        let loomDir = try locateBundledLoomDirectory()
        let appLoomURL = loomDir.appendingPathComponent("app.loom")
        let manifestURL = loomDir.appendingPathComponent("obelisk.library.json")

        guard FileManager.default.fileExists(atPath: appLoomURL.path) else {
            throw LoomBundleVerificationError.missingResourceFile(appLoomURL.path)
        }
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw LoomBundleVerificationError.missingResourceFile(manifestURL.path)
        }

        let appData = try Data(contentsOf: appLoomURL)
        guard !appData.isEmpty else {
            throw LoomBundleVerificationError.emptyLoomSource(appLoomURL.path)
        }
        guard let appSource = String(data: appData, encoding: .utf8) else {
            throw LoomBundleVerificationError.unreadableUTF8(appLoomURL.path)
        }
        guard !appSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LoomBundleVerificationError.emptyLoomSource(appLoomURL.path)
        }

        let manifestData = try Data(contentsOf: manifestURL)
        let manifest: LoomManifestDocument
        do {
            manifest = try JSONDecoder().decode(LoomManifestDocument.self, from: manifestData)
        } catch {
            throw LoomBundleVerificationError.invalidManifest(String(describing: error))
        }

        guard manifest.name == "obelisk" else {
            throw LoomBundleVerificationError.contractMismatch(
                "Expected library name 'obelisk', found '\(manifest.name)'"
            )
        }
        guard !manifest.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LoomBundleVerificationError.contractMismatch("Manifest library summary must not be empty")
        }

        let expectedSpecs = HostDispatcher.libraryFunctionSpecs
        guard manifest.functions.count == expectedSpecs.count else {
            throw LoomBundleVerificationError.contractMismatch(
                "Expected \(expectedSpecs.count) functions in obelisk.library.json, found \(manifest.functions.count)"
            )
        }

        let manifestByName = Dictionary(uniqueKeysWithValues: manifest.functions.map { ($0.name, $0) })
        guard manifestByName.count == manifest.functions.count else {
            throw LoomBundleVerificationError.contractMismatch("Duplicate function names in obelisk.library.json")
        }

        for spec in expectedSpecs {
            let fullName = spec.name.hasPrefix("obelisk.") ? spec.name : "obelisk.\(spec.name)"
            guard let entry = manifestByName[fullName] else {
                throw LoomBundleVerificationError.contractMismatch(
                    "Missing function '\(fullName)' in obelisk.library.json"
                )
            }
            if entry.parameters != spec.parameters {
                throw LoomBundleVerificationError.contractMismatch(
                    "Parameter mismatch on '\(fullName)': manifest=\(entry.parameters), host=\(spec.parameters)"
                )
            }
            if entry.optional != spec.optional {
                throw LoomBundleVerificationError.contractMismatch(
                    "Optional count mismatch on '\(fullName)': manifest=\(entry.optional), host=\(spec.optional)"
                )
            }
            if entry.kind != spec.kindString {
                throw LoomBundleVerificationError.contractMismatch(
                    "Kind mismatch on '\(fullName)': manifest=\(entry.kind), host=\(spec.kindString)"
                )
            }
            if entry.access != spec.access {
                throw LoomBundleVerificationError.contractMismatch(
                    "Access mismatch on '\(fullName)': manifest=\(entry.access), host=\(spec.access)"
                )
            }
            if entry.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LoomBundleVerificationError.contractMismatch(
                    "Empty summary on '\(fullName)' in obelisk.library.json"
                )
            }
        }

        var compiledNodes: Int? = nil
        #if os(macOS)
        let probePaths = ObeliskPaths.forExplicitDatabase(dbPath: "/nonexistent/obelisk-verify.sqlite")
        let probeDispatcher = HostDispatcher(paths: probePaths)
        let bridge = LoomBridge(dispatcher: probeDispatcher, watcher: nil)
        let libraries = bridge.makeLibraries()
        let missingImpls = libraries.unimplemented.filter { $0.hasPrefix("obelisk.") }
        if !missingImpls.isEmpty {
            throw LoomBundleVerificationError.contractMismatch(
                "Unimplemented obelisk host functions: \(missingImpls.joined(separator: ", "))"
            )
        }
        do {
            let doc = try LoomCompiler.compile(
                appSource,
                prelude: nil,
                libraries: libraries,
                trust: .app,
                modules: LoomModules.fileResolver(root: loomDir),
                sourceID: appLoomURL.path
            )
            if let violation = libraries.violation(doc, trust: .app) {
                throw LoomBundleVerificationError.compileFailed(violation)
            }
            compiledNodes = doc.nodes.count
        } catch let error as LoomBundleVerificationError {
            throw error
        } catch {
            throw LoomBundleVerificationError.compileFailed(String(describing: error))
        }
        #endif

        return LoomBundleVerificationReport(
            ok: true,
            loomDirectory: loomDir.path,
            appLoomPath: appLoomURL.path,
            manifestPath: manifestURL.path,
            appLoomBytes: appData.count,
            libraryName: manifest.name,
            functionCount: manifest.functions.count,
            compiledNodeCount: compiledNodes
        )
    }
}

private extension HostFunctionSpec {
    var kindString: String {
        String(describing: kind)
    }
}

// MARK: - macOS LoomCore.Value Bridge & 14-Function Host Library

#if os(macOS)
private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
}

enum LoomValueConverter {
    private static let maxLoomStringBytes = max(65_536, LoomRuntimeLimits.stringBytes - 128)

    static func toLoomValue(_ value: BridgeValue) -> Value {
        var shapeCache: [Int: LoomShape] = [:]
        return convertToLoom(value, shapeCache: &shapeCache)
    }

    static func toLoomState(_ state: [String: BridgeValue]) -> [String: Value] {
        var shapeCache: [Int: LoomShape] = [:]
        var out: [String: Value] = [:]
        out.reserveCapacity(state.count)
        for (key, value) in state {
            out[key] = convertToLoom(value, shapeCache: &shapeCache)
        }
        return out
    }

    static func toBridgeValue(_ value: Value) -> BridgeValue {
        switch value {
        case .null:
            return .null
        case let .bool(flag):
            return .bool(flag)
        case let .int(number):
            return .int(number)
        case let .double(number):
            return number.isFinite ? .double(number) : .null
        case let .string(text):
            return .string(text)
        case let .list(items):
            return .list(items.map(toBridgeValue))
        case let .record(record):
            var dict: [String: BridgeValue] = [:]
            dict.reserveCapacity(record.count)
            for (key, fieldValue) in record {
                dict[key] = toBridgeValue(fieldValue)
            }
            return .record(dict)
        case .spans:
            return .string(value.text)
        }
    }

    private static func convertToLoom(_ value: BridgeValue, shapeCache: inout [Int: LoomShape]) -> Value {
        switch value {
        case .null:
            return .null
        case let .bool(flag):
            return .bool(flag)
        case let .int(number):
            return .int(number)
        case let .double(number):
            return number.isFinite ? .double(number) : .null
        case let .string(text):
            return .string(clampString(text))
        case let .list(items):
            var converted: [Value] = []
            converted.reserveCapacity(items.count)
            for item in items {
                converted.append(convertToLoom(item, shapeCache: &shapeCache))
            }
            return .list(converted)
        case let .record(fields):
            guard !fields.isEmpty else {
                return .record(LoomRecord())
            }
            if let cachedShape = shapeCache[fields.count], cachedShape.count == fields.count {
                var matchedValues: [Value] = []
                matchedValues.reserveCapacity(cachedShape.count)
                var allMatched = true
                for key in cachedShape.keys {
                    guard let fieldVal = fields[key] else {
                        allMatched = false
                        break
                    }
                    matchedValues.append(convertToLoom(fieldVal, shapeCache: &shapeCache))
                }
                if allMatched && matchedValues.count == cachedShape.count {
                    return .record(LoomRecord(shape: cachedShape, values: matchedValues))
                }
            }
            let sortedKeys = fields.keys.sorted()
            let shape = LoomShape.of(sorted: sortedKeys)
            shapeCache[sortedKeys.count] = shape
            var sortedValues: [Value] = []
            sortedValues.reserveCapacity(sortedKeys.count)
            for key in sortedKeys {
                if let fieldVal = fields[key] {
                    sortedValues.append(convertToLoom(fieldVal, shapeCache: &shapeCache))
                } else {
                    sortedValues.append(.null)
                }
            }
            return .record(LoomRecord(shape: shape, values: sortedValues))
        }
    }

    private static func clampString(_ text: String) -> String {
        guard text.utf8.count > maxLoomStringBytes else { return text }
        let suffix = "\n… [truncated]"
        let budget = max(0, maxLoomStringBytes - suffix.utf8.count)
        let prefix = String(decoding: text.utf8.prefix(budget), as: UTF8.self)
        return prefix + suffix
    }
}

final class LoomBridge: @unchecked Sendable {
    let dispatcher: HostDispatcher
    private weak var watcher: FSEventsWatcher?
    private let queryQueue = DispatchQueue(label: "com.obelisk.loom.bridge.query", qos: .userInitiated)
    private let taskQueue = DispatchQueue(label: "com.obelisk.loom.bridge.task", qos: .utility)

    init(dispatcher: HostDispatcher, watcher: FSEventsWatcher?) {
        self.dispatcher = dispatcher
        self.watcher = watcher
    }

    static func makeObeliskLibrary() -> LoomLibrary {
        let functions: [LoomFunction] = HostDispatcher.libraryFunctionSpecs.map { spec in
            let fullName = spec.name.hasPrefix("obelisk.") ? spec.name : "obelisk.\(spec.name)"
            let kind = Self.mapFunctionKind(spec.kindString)
            let access = Self.mapAccess(spec.access)
            return LoomFunction(
                fullName,
                spec.parameters,
                optional: spec.optional,
                kind: kind,
                access: access,
                summary: spec.summary
            )
        }
        return LoomLibrary(
            name: "obelisk",
            summary: "Obelisk read-only SQLite evidence index and macOS host bridge.",
            functions: functions
        )
    }

    func makeLibraries() -> LoomLibraries {
        let obeliskLibrary = Self.makeObeliskLibrary()
        let libraries = LoomLibraries.standard.merged(with: LoomLibraries([obeliskLibrary]))
        let dispatcher = self.dispatcher
        let queryQueue = self.queryQueue
        let taskQueue = self.taskQueue

        for spec in HostDispatcher.libraryFunctionSpecs {
            let fullName = spec.name.hasPrefix("obelisk.") ? spec.name : "obelisk.\(spec.name)"
            switch spec.kindString {
            case "async":
                let targetQueue = Self.isLongRunningTask(fullName) ? taskQueue : queryQueue
                let waivesTimeout = (fullName == "obelisk.rebuildIndex")
                let triggersFSCheck = Self.mutatesFilesystem(fullName)
                libraries.implementAsync(fullName) { [weak watcher = self.watcher] args, call in
                    if call.isCancelled { return }
                    if waivesTimeout {
                        call.waiveTimeout()
                    }
                    let bridgeArgs = args.map(LoomValueConverter.toBridgeValue)
                    let callBox = UncheckedSendable(value: call)
                    targetQueue.async { [weak watcher] in
                        if callBox.value.isCancelled { return }
                        do {
                            let bridgeReply = try dispatcher.invoke(fullName, args: bridgeArgs)
                            if callBox.value.isCancelled { return }
                            let loomReply = LoomValueConverter.toLoomValue(bridgeReply)
                            callBox.value.reply(loomReply)
                            if triggersFSCheck {
                                watcher?.checkNow()
                            }
                        } catch {
                            if callBox.value.isCancelled { return }
                            callBox.value.fail(.string(Self.describeError(error)))
                        }
                    }
                }

            case "action":
                switch fullName {
                case "obelisk.copyText":
                    libraries.implementAction(fullName) { args, _ in
                        guard let text = args.first?.asString else { return }
                        Self.copyToPasteboard(text)
                    }

                case "obelisk.revealPath":
                    let homeDir = dispatcher.paths.homeDir
                    libraries.implementAction(fullName) { args, _ in
                        guard let rawPath = args.first?.asString else { return }
                        queryQueue.async {
                            guard let targetPath = Self.resolveRevealablePath(rawPath, homeDir: homeDir) else {
                                return
                            }
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    NSWorkspace.shared.activateFileViewerSelecting([
                                        URL(fileURLWithPath: targetPath)
                                    ])
                                }
                            }
                        }
                    }

                case "obelisk.openFileReference":
                    libraries.implementAction(fullName) { args, _ in
                        let rawSessionId = args.count > 0 ? args[0].asString : nil
                        let rawMemoryId = args.count > 1 ? args[1].asString : nil
                        let rawTarget = args.count > 2 ? (args[2].asString ?? "") : ""
                        let sessionId = (rawSessionId?.isEmpty == false) ? rawSessionId : nil
                        let memoryId = (rawMemoryId?.isEmpty == false) ? rawMemoryId : nil
                        guard !rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return
                        }
                        queryQueue.async {
                            guard let resolved = dispatcher.resolveFileAction(
                                sessionId: sessionId,
                                memoryId: memoryId,
                                rawTarget: rawTarget
                            ) else {
                                return
                            }
                            guard Self.isRegularFileOnDisk(resolved.filePath) else {
                                return
                            }
                            let editorURL = Self.validatedEditorSchemeURL(from: resolved)
                            let safeFilePath = resolved.filePath
                            DispatchQueue.main.async {
                                MainActor.assumeIsolated {
                                    // Security invariant: NSWorkspace.shared.open is ONLY invoked
                                    // with an allowlisted non-file editor URL scheme (vscode, cursor,
                                    // windsurf, zed, vscode-insiders), NEVER a file:// URL.
                                    if let editorURL,
                                       let scheme = editorURL.scheme?.lowercased(),
                                       PersistedProviderSettings.supportedEditorSchemes.contains(scheme),
                                       scheme != "file",
                                       NSWorkspace.shared.open(editorURL) {
                                        return
                                    }
                                    NSWorkspace.shared.activateFileViewerSelecting([
                                        URL(fileURLWithPath: safeFilePath)
                                    ])
                                }
                            }
                        }
                    }

                default:
                    libraries.implementAction(fullName) { _, _ in }
                }

            case "source":
                libraries.implementSource(fullName) { [weak watcher = self.watcher] _, _, emit in
                    guard let watcher else {
                        return {}
                    }
                    let emitBox = UncheckedSendable(value: emit)
                    return watcher.subscribe { revision in
                        emitBox.value(.int(revision))
                    }
                }

            case "pure":
                libraries.implement(fullName) { args in
                    let bridgeArgs = args.map(LoomValueConverter.toBridgeValue)
                    guard let result = try? dispatcher.invoke(fullName, args: bridgeArgs) else {
                        return .null
                    }
                    return LoomValueConverter.toLoomValue(result)
                }

            default:
                break
            }
        }

        return libraries
    }

    static func copyToPasteboard(_ text: String) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                NSPasteboard.general.clearContents()
                _ = NSPasteboard.general.setString(text, forType: .string)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    NSPasteboard.general.clearContents()
                    _ = NSPasteboard.general.setString(text, forType: .string)
                }
            }
        }
    }

    // MARK: - Private Helpers

    private static func mapFunctionKind(_ kind: String) -> LoomFunction.Kind {
        switch kind {
        case "pure":
            return .pure
        case "action":
            return .action
        case "source":
            return .source
        case "async":
            return .async
        default:
            return .async
        }
    }

    private static func mapAccess(_ access: String) -> LoomAccess {
        switch access {
        case "public":
            return .public
        case "user":
            return .user
        default:
            return .app
        }
    }

    private static func isLongRunningTask(_ fullName: String) -> Bool {
        fullName == "obelisk.rebuildIndex" || fullName == "obelisk.createSpotlightExclusion"
    }

    private static func mutatesFilesystem(_ fullName: String) -> Bool {
        fullName == "obelisk.rebuildIndex" || fullName == "obelisk.createSpotlightExclusion"
    }

    private static func describeError(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        return String(describing: error)
    }

    private static func resolveRevealablePath(_ rawPath: String, homeDir: String) -> String? {
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let expanded: String
        if rawPath == "~" {
            expanded = homeDir
        } else if rawPath.hasPrefix("~/") {
            expanded = (homeDir as NSString).appendingPathComponent(String(rawPath.dropFirst(2)))
        } else {
            expanded = rawPath
        }
        guard expanded.hasPrefix("/") else {
            return nil
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: expanded) {
            return expanded
        }
        let parent = (expanded as NSString).deletingLastPathComponent
        if !parent.isEmpty && fm.fileExists(atPath: parent) {
            return parent
        }
        return nil
    }

    private static func isRegularFileOnDisk(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func validatedEditorSchemeURL(from resolved: ResolvedFileReference) -> URL? {
        guard let url = URL(string: resolved.editorURLString),
              let scheme = url.scheme?.lowercased(),
              PersistedProviderSettings.supportedEditorSchemes.contains(scheme),
              scheme != "file" else {
            return nil
        }
        return url
    }
}
#endif
