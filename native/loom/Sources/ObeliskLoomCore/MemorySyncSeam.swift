// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

public enum MemorySyncSecretPolicy: String, Sendable, Equatable, Codable {
    case reject
    case redact
}

public enum MemorySyncError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    case unredactedSecretDetected(memoryId: String, pattern: String)

    public var description: String {
        switch self {
        case let .unredactedSecretDetected(memoryId, pattern):
            return "Memory '\(memoryId)' failed pre-push secret check (\(pattern)); redact before syncing"
        }
    }

    public var errorDescription: String? {
        description
    }
}

public struct MemorySyncPayloadItem: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let project: String?
    public let summary: String?
    public let body: String?
    public let anchorsJson: String?
    public let createdAt: String
    public let updatedAt: String
    public let deletedAt: String?
    public let deletedReason: String?
    public let contentHash: String?
    public let syncVersion: Int64?
    public let isTombstone: Bool

    public init(
        id: String,
        project: String?,
        summary: String?,
        body: String?,
        anchorsJson: String?,
        createdAt: String,
        updatedAt: String,
        deletedAt: String?,
        deletedReason: String?,
        contentHash: String?,
        syncVersion: Int64?,
        isTombstone: Bool
    ) {
        self.id = id
        self.project = project
        self.summary = summary
        self.body = body
        self.anchorsJson = anchorsJson
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.deletedReason = deletedReason
        self.contentHash = contentHash
        self.syncVersion = syncVersion
        self.isTombstone = isTombstone
    }
}

public struct MemorySyncEnvelope: Sendable, Equatable, Codable {
    public let schemaVersion: Int
    public let itemCount: Int
    public let redactedCount: Int
    public let maxSyncVersion: Int64?
    public let items: [MemorySyncPayloadItem]

    public init(
        schemaVersion: Int = 1,
        itemCount: Int,
        redactedCount: Int,
        maxSyncVersion: Int64?,
        items: [MemorySyncPayloadItem]
    ) {
        self.schemaVersion = schemaVersion
        self.itemCount = itemCount
        self.redactedCount = redactedCount
        self.maxSyncVersion = maxSyncVersion
        self.items = items
    }
}

/// Sync-ready boundary strictly isolated to `[MemoryRecord]`.
///
/// Privacy invariant (Issue #1 Track 3):
/// - Accepts ONLY `[MemoryRecord]`.
/// - Has zero access to SQLite connections or transcript tables (`sessions`, `messages`,
///   `tool_calls`, `tool_results`, `subagents`, `workflows`, `summaries`, `index_state`).
/// - Strips machine-local filesystem `path` and joined `sessionTitle` / `sessionId` fields.
/// - Enforces secret detection/redaction on `summary`, `body`, and `anchorsJson` prior to push.
public enum MemorySyncSeam {
    private struct SecretPattern: Sendable {
        let label: String
        let pattern: String
    }

    private static let secretPatterns: [SecretPattern] = [
        SecretPattern(label: "private-key", pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#),
        SecretPattern(label: "api-key-sk", pattern: #"\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{20,}\b"#),
        SecretPattern(label: "github-token", pattern: #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"#),
        SecretPattern(label: "aws-access-key", pattern: #"\bAKIA[0-9A-Z]{16}\b"#),
        SecretPattern(label: "slack-token", pattern: #"\bxox[baprs]-[A-Za-z0-9-]{12,}\b"#),
        SecretPattern(label: "bearer-token", pattern: #"(?i)\bbearer\s+[A-Za-z0-9._~+/-]{20,}=*"#),
        SecretPattern(
            label: "credential-assignment",
            pattern: #"(?i)\b(?:api[_-]?key|client[_-]?secret|access[_-]?token|secret[_-]?key|password)\s*[:=]\s*['"]?[A-Za-z0-9._~+/=-]{16,}['"]?"#
        ),
    ]

    public static func detectUnredactedSecret(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for rule in secretPatterns {
            if let regex = try? NSRegularExpression(pattern: rule.pattern),
               regex.firstMatch(in: text, options: [], range: fullRange) != nil
            {
                return rule.label
            }
        }
        return nil
    }

    public static func redactSecrets(in text: String) -> (redacted: String, replacements: Int) {
        guard !text.isEmpty else { return (text, 0) }
        var working = text
        var total = 0
        for rule in secretPatterns {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            let range = NSRange(working.startIndex..<working.endIndex, in: working)
            let matches = regex.numberOfMatches(in: working, options: [], range: range)
            if matches > 0 {
                total += matches
                working = regex.stringByReplacingMatches(
                    in: working,
                    options: [],
                    range: range,
                    withTemplate: "[REDACTED]"
                )
            }
        }
        return (working, total)
    }

    public static func preparePushEnvelope(
        records: [MemoryRecord],
        sinceSyncVersion: Int64? = nil,
        secretPolicy: MemorySyncSecretPolicy = .reject
    ) throws -> MemorySyncEnvelope {
        var items: [MemorySyncPayloadItem] = []
        items.reserveCapacity(records.count)
        var totalRedactions = 0
        var maxVersion: Int64? = nil

        for record in records {
            if let threshold = sinceSyncVersion,
               let rv = record.syncVersion,
               rv <= threshold
            {
                continue
            }

            let isTombstone = record.isArchived
            var cleanSummary = record.summary
            var cleanBody = isTombstone ? nil : record.body
            var cleanAnchors = isTombstone ? nil : record.anchorsJson

            switch secretPolicy {
            case .reject:
                if let s = cleanSummary, let hit = detectUnredactedSecret(in: s) {
                    throw MemorySyncError.unredactedSecretDetected(memoryId: record.id, pattern: hit)
                }
                if let b = cleanBody, let hit = detectUnredactedSecret(in: b) {
                    throw MemorySyncError.unredactedSecretDetected(memoryId: record.id, pattern: hit)
                }
                if let a = cleanAnchors, let hit = detectUnredactedSecret(in: a) {
                    throw MemorySyncError.unredactedSecretDetected(memoryId: record.id, pattern: hit)
                }
            case .redact:
                if let s = cleanSummary {
                    let res = redactSecrets(in: s)
                    cleanSummary = res.redacted
                    totalRedactions += res.replacements
                }
                if let b = cleanBody {
                    let res = redactSecrets(in: b)
                    cleanBody = res.redacted
                    totalRedactions += res.replacements
                }
                if let a = cleanAnchors {
                    let res = redactSecrets(in: a)
                    cleanAnchors = res.redacted
                    totalRedactions += res.replacements
                }
            }

            let effectiveHash: String?
            if isTombstone {
                effectiveHash = nil
            } else if let b = cleanBody {
                effectiveHash = SHA256Hasher.hexDigest(of: b)
            } else {
                effectiveHash = record.contentHash
            }

            if let v = record.syncVersion {
                maxVersion = max(maxVersion ?? v, v)
            }

            items.append(
                MemorySyncPayloadItem(
                    id: record.id,
                    project: record.project,
                    summary: cleanSummary,
                    body: cleanBody,
                    anchorsJson: cleanAnchors,
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt,
                    deletedAt: record.deletedAt,
                    deletedReason: record.deletedReason,
                    contentHash: effectiveHash,
                    syncVersion: record.syncVersion,
                    isTombstone: isTombstone
                )
            )
        }

        return MemorySyncEnvelope(
            schemaVersion: 1,
            itemCount: items.count,
            redactedCount: totalRedactions,
            maxSyncVersion: maxVersion,
            items: items
        )
    }

    public static func preparePushItems(
        records: [MemoryRecord],
        sinceSyncVersion: Int64? = nil,
        secretPolicy: MemorySyncSecretPolicy = .reject
    ) throws -> [MemorySyncPayloadItem] {
        try preparePushEnvelope(
            records: records,
            sinceSyncVersion: sinceSyncVersion,
            secretPolicy: secretPolicy
        ).items
    }

    public static func serializePushPayload(
        records: [MemoryRecord],
        sinceSyncVersion: Int64? = nil,
        secretPolicy: MemorySyncSecretPolicy = .reject,
        prettyPrinted: Bool = false
    ) throws -> Data {
        let envelope = try preparePushEnvelope(
            records: records,
            sinceSyncVersion: sinceSyncVersion,
            secretPolicy: secretPolicy
        )
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(envelope)
    }
}
