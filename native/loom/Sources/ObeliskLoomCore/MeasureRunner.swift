// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
#endif

public struct MeasureReport: Sendable, Equatable, Codable {
    public let platform: String
    public let dbPath: String
    public let dbInitialized: Bool
    public let sessionCount: Int
    public let memoryCount: Int
    public let dbOpenMs: Double
    public let initialQueryMs: Double
    public let loomCompileMs: Double
    public let firstFrameMs: Double
    public let launchToFirstFrameMs: Double
    public let residentMemoryBytes: UInt64
    public let residentMemoryMB: Double
    public let footprintBytes: UInt64
    public let footprintMB: Double

    public init(
        platform: String,
        dbPath: String,
        dbInitialized: Bool,
        sessionCount: Int,
        memoryCount: Int,
        dbOpenMs: Double,
        initialQueryMs: Double,
        loomCompileMs: Double,
        firstFrameMs: Double,
        launchToFirstFrameMs: Double,
        residentMemoryBytes: UInt64,
        residentMemoryMB: Double,
        footprintBytes: UInt64,
        footprintMB: Double
    ) {
        self.platform = platform
        self.dbPath = dbPath
        self.dbInitialized = dbInitialized
        self.sessionCount = sessionCount
        self.memoryCount = memoryCount
        self.dbOpenMs = dbOpenMs
        self.initialQueryMs = initialQueryMs
        self.loomCompileMs = loomCompileMs
        self.firstFrameMs = firstFrameMs
        self.launchToFirstFrameMs = launchToFirstFrameMs
        self.residentMemoryBytes = residentMemoryBytes
        self.residentMemoryMB = residentMemoryMB
        self.footprintBytes = footprintBytes
        self.footprintMB = footprintMB
    }

    public func toJSONData(prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        return try encoder.encode(self)
    }

    public func toJSONString(prettyPrinted: Bool = true) throws -> String {
        let data = try toJSONData(prettyPrinted: prettyPrinted)
        return String(decoding: data, as: UTF8.self)
    }
}

public enum MeasureRunner {
    public static func measure(
        dispatcher: HostDispatcher,
        uiHook: (([String: BridgeValue]) throws -> (compileMs: Double, firstFrameMs: Double))? = nil
    ) throws -> MeasureReport {
        let t0 = DispatchTime.now().uptimeNanoseconds

        let dbInitialized = try dispatcher.openDatabaseForMeasure()
        let tDbOpen = DispatchTime.now().uptimeNanoseconds

        let initialState = try dispatcher.buildInitialState()
        let tInitialQuery = DispatchTime.now().uptimeNanoseconds

        let sessionCount = initialState["totalSessions"]?.asInt ?? 0
        let memoryCount = initialState["activeMemories"]?.asInt ?? 0

        let compileMs: Double
        let firstFrameMs: Double
        if let uiHook {
            let uiTimings = try uiHook(initialState)
            compileMs = max(0.0, uiTimings.compileMs)
            firstFrameMs = max(0.0, uiTimings.firstFrameMs)
        } else {
            compileMs = 0.0
            firstFrameMs = 0.0
        }

        let tEnd = DispatchTime.now().uptimeNanoseconds

        let dbOpenMs = max(0.001, Double(tDbOpen &- t0) / 1_000_000.0)
        let initialQueryMs = max(0.001, Double(tInitialQuery &- tDbOpen) / 1_000_000.0)
        let launchToFirstFrameMs = max(0.001, Double(tEnd &- t0) / 1_000_000.0)

        let memory = currentMemoryFootprint()
        let rssMB = Double(memory.rssBytes) / 1_048_576.0
        let footprintMB = Double(memory.footprintBytes) / 1_048_576.0

        #if os(macOS)
        let platformLabel = "macos"
        #else
        let platformLabel = "linux-headless"
        #endif

        return MeasureReport(
            platform: platformLabel,
            dbPath: dispatcher.paths.dbPath,
            dbInitialized: dbInitialized,
            sessionCount: sessionCount,
            memoryCount: memoryCount,
            dbOpenMs: roundToThousandths(dbOpenMs),
            initialQueryMs: roundToThousandths(initialQueryMs),
            loomCompileMs: roundToThousandths(compileMs),
            firstFrameMs: roundToThousandths(firstFrameMs),
            launchToFirstFrameMs: roundToThousandths(launchToFirstFrameMs),
            residentMemoryBytes: memory.rssBytes,
            residentMemoryMB: roundToThousandths(rssMB),
            footprintBytes: memory.footprintBytes,
            footprintMB: roundToThousandths(footprintMB)
        )
    }

    public static func currentMemoryFootprint() -> (rssBytes: UInt64, footprintBytes: UInt64) {
        #if os(macOS)
        let selfTask = task_self_trap()

        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let vmResult: kern_return_t = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(selfTask, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
            }
        }

        var basicInfo = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let basicResult: kern_return_t = withUnsafeMutablePointer(to: &basicInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
                task_info(selfTask, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &basicCount)
            }
        }

        let rss: UInt64
        if basicResult == KERN_SUCCESS {
            rss = UInt64(basicInfo.resident_size)
        } else if vmResult == KERN_SUCCESS {
            rss = UInt64(vmInfo.resident_size)
        } else {
            rss = 0
        }

        let footprint = vmResult == KERN_SUCCESS ? UInt64(vmInfo.phys_footprint) : rss
        return (rssBytes: rss, footprintBytes: footprint)
        #else
        if let contents = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) {
            let fields = contents.split(whereSeparator: \.isWhitespace)
            if fields.count >= 2, let residentPages = UInt64(fields[1]) {
                let rawPageSize = sysconf(Int32(_SC_PAGESIZE))
                let pageSize = rawPageSize > 0 ? UInt64(rawPageSize) : 4_096
                let rss = residentPages &* pageSize
                return (rssBytes: rss, footprintBytes: rss)
            }
        }
        return (rssBytes: 0, footprintBytes: 0)
        #endif
    }

    private static func roundToThousandths(_ value: Double) -> Double {
        (value * 1_000.0).rounded() / 1_000.0
    }
}
