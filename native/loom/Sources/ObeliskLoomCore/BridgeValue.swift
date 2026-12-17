// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation

public enum BridgeValueError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidJSON(String)
    case nonFiniteDouble(Double)

    public var description: String {
        switch self {
        case let .invalidJSON(reason):
            return "Invalid BridgeValue JSON: \(reason)"
        case let .nonFiniteDouble(value):
            return "Non-finite BridgeValue double cannot be encoded to JSON: \(value)"
        }
    }
}

public enum BridgeValue: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case list([BridgeValue])
    case record([String: BridgeValue])

    public var asString: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var asInt: Int? {
        switch self {
        case let .int(value):
            return value
        case let .double(value):
            return Int(exactly: value)
        default:
            return nil
        }
    }

    public var asBool: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var asDouble: Double? {
        switch self {
        case let .double(value):
            return value
        case let .int(value):
            return Double(value)
        default:
            return nil
        }
    }

    public var asList: [BridgeValue]? {
        if case let .list(values) = self { return values }
        return nil
    }

    public var asRecord: [String: BridgeValue]? {
        if case let .record(values) = self { return values }
        return nil
    }

    public subscript(key: String) -> BridgeValue? {
        guard case let .record(values) = self else { return nil }
        return values[key]
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([BridgeValue].self) {
            self = .list(value)
        } else if let value = try? container.decode([String: BridgeValue].self) {
            self = .record(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value for BridgeValue"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            guard value.isFinite else {
                throw BridgeValueError.nonFiniteDouble(value)
            }
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .list(values):
            try container.encode(values)
        case let .record(values):
            try container.encode(values)
        }
    }

    public func toJSONData(prettyPrinted: Bool = false) throws -> Data {
        try validateFiniteNumbers()
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(self)
    }

    public func toJSONString(prettyPrinted: Bool = false) throws -> String {
        let data = try toJSONData(prettyPrinted: prettyPrinted)
        return String(decoding: data, as: UTF8.self)
    }

    public static func fromJSONData(_ data: Data) throws -> BridgeValue {
        do {
            return try JSONDecoder().decode(BridgeValue.self, from: data)
        } catch {
            throw BridgeValueError.invalidJSON(String(describing: error))
        }
    }

    public static func fromJSONString(_ string: String) -> BridgeValue? {
        guard !string.isEmpty else { return nil }
        return try? fromJSONData(Data(string.utf8))
    }

    private func validateFiniteNumbers() throws {
        switch self {
        case let .double(value):
            if !value.isFinite {
                throw BridgeValueError.nonFiniteDouble(value)
            }
        case let .list(values):
            for item in values {
                try item.validateFiniteNumbers()
            }
        case let .record(values):
            for (_, item) in values {
                try item.validateFiniteNumbers()
            }
        case .null, .bool, .int, .string:
            break
        }
    }
}

extension BridgeValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) {
        self = .null
    }
}

extension BridgeValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension BridgeValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) {
        self = .int(value)
    }
}

extension BridgeValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension BridgeValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension BridgeValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: BridgeValue...) {
        self = .list(elements)
    }
}

extension BridgeValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, BridgeValue)...) {
        var dict: [String: BridgeValue] = [:]
        dict.reserveCapacity(elements.count)
        for (key, value) in elements {
            dict[key] = value
        }
        self = .record(dict)
    }
}
