import Foundation
import XCTest
@testable import SweepPkgCore

final class SystemResourceInspectionTests: XCTestCase {
    private func process(startedAt: String = "start", time: UInt64 = 1_000_000_000,
                         cpu: UInt64? = 100, rss: UInt64? = 1000,
                         read: UInt64? = 100, written: UInt64? = 100) -> ObservedResourceProcess {
        .init(pid: 42, startedAt: startedAt, observedAt: "2026-12-29T00:00:00.000Z", rssBytes: rss,
              cpuNanoseconds: cpu, readBytes: read, writtenBytes: written, projects: [], ownership: "unattributed",
              resourceReferences: [], evidenceRefs: [], stopRisk: "unknown", monotonicNanoseconds: time)
    }

    private func interval(_ before: ObservedResourceProcess?, _ after: ObservedResourceProcess?) throws -> SystemActivityInterval {
        let first = SystemActivitySample(index: 1, observedAt: "2026-12-29T00:00:00.000Z", coverage: "complete",
                                         gaps: [], processes: before.map { [$0] } ?? [])
        let second = SystemActivitySample(index: 2, observedAt: "2026-12-29T00:00:00.010Z", coverage: "complete",
                                          gaps: [], processes: after.map { [$0] } ?? [])
        return try XCTUnwrap(SystemActivitySampling.intervals(from: first, to: second, pids: [42]).first)
    }

    func testSamplingUsesActualMonotonicElapsedAndPreservesMulticoreAndSignedRSS() throws {
        // External counter/clock observations: wall time is only 10ms, but monotonic elapsed is 2s.
        let delta = try interval(process(), process(time: 3_000_000_000, cpu: 5_000_000_100, rss: 700,
                                                    read: 900, written: 500))
        XCTAssertEqual(delta.elapsedNanoseconds, 2_000_000_000)
        XCTAssertEqual(delta.cpuPercent, 250)
        XCTAssertEqual(delta.rssDeltaBytes, -300)
        XCTAssertEqual(delta.readDeltaBytes, 800)
        XCTAssertEqual(delta.writtenDeltaBytes, 400)
        XCTAssertEqual(delta.readBytesPerSecond, 400)
        XCTAssertEqual(delta.writtenBytesPerSecond, 200)
        XCTAssertTrue(delta.gaps.isEmpty)
    }

    func testSamplingNeverJoinsMissingOrReusedProcessOrInvalidTime() throws {
        let cases: [(ObservedResourceProcess?, ObservedResourceProcess?, String)] = [
            (process(), nil, "process_observation_missing"), (nil, process(), "process_observation_missing"),
            (process(), process(startedAt: "replacement", time: 2_000_000_000), "process_identity_changed"),
            (process(), process(), "elapsed_time_invalid"),
            (process(), process(time: 999), "elapsed_time_invalid")
        ]
        for (before, after, code) in cases {
            let change = try interval(before, after)
            XCTAssertEqual(change.gaps.map(\.code), [code])
            XCTAssertNil(change.cpuPercent)
            XCTAssertNil(change.rssDeltaBytes)
            XCTAssertNil(change.readDeltaBytes)
            XCTAssertNil(change.writtenDeltaBytes)
            XCTAssertNil(change.readBytesPerSecond)
            XCTAssertNil(change.writtenBytesPerSecond)
        }
    }

    func testSamplingMissingAndResetCountersInvalidateOnlyTheirMetric() throws {
        let cases: [(UInt64?, UInt64?, String?)] = [(nil, 100, "metric_unavailable"), (100, nil, "metric_unavailable"),
                                                   (100, 99, "counter_reset"), (0, UInt64.max, nil)]
        for (first, second, code) in cases {
            let change = try interval(process(cpu: first, read: first, written: first),
                                      process(time: 2_000_000_000, cpu: second, rss: 2000, read: second, written: second))
            XCTAssertEqual(change.rssDeltaBytes, 1000)
            if let code {
                XCTAssertEqual(change.gaps.map(\.code), [code, code, code])
                XCTAssertNil(change.cpuPercent)
                XCTAssertNil(change.readBytesPerSecond)
                XCTAssertNil(change.writtenBytesPerSecond)
            } else {
                XCTAssertTrue(change.gaps.isEmpty)
                XCTAssertNotNil(change.cpuPercent)
                XCTAssertEqual(change.readDeltaBytes, UInt64.max)
            }
        }
        let missingRSS = try interval(process(rss: nil), process(time: 2_000_000_000))
        XCTAssertNil(missingRSS.rssDeltaBytes)
        XCTAssertEqual(missingRSS.cpuPercent, 0)
        let overflowingRSS = try interval(process(rss: 0), process(time: 2_000_000_000, rss: UInt64.max))
        XCTAssertNil(overflowingRSS.rssDeltaBytes)
        XCTAssertEqual(overflowingRSS.gaps.map(\.code), ["rss_delta_overflow"])
    }

    func testCounterConversionPreservesPrecisionAndRejectsOverflow() {
        let cases: [(UInt64, UInt32, UInt32, UInt64?)] = [
            (24, 125, 3, 1_000), (25, 125, 3, 1_041),
            (123, 1_000_000_000, 100, 1_230_000_000),
            (UInt64.max, 1, 1, UInt64.max), (UInt64.max, 2, 1, nil),
            (UInt64.max, 1, 0, nil)
        ]
        for (ticks, numerator, denominator, expected) in cases {
            XCTAssertEqual(NativeResourceProbe.nanoseconds(ticks, numerator: numerator, denominator: denominator), expected)
        }
    }

    func testStartupCluesOnlyUseRuntimeEntryBeforeSensitiveArguments() {
        let cases: [([String], String, String?, [String])] = [
            (["python3", "-I", "-S", "/workspace/_npx/id/entry.py", "--password", "/workspace/secret"], "/usr/bin/python3", nil, ["/workspace/_npx/id/entry.py"]),
            (["node", "app.js", "--token=/workspace/secret"], "/usr/bin/node", "/workspace", ["/workspace/app.js"]),
            (["python3", "-c", "/workspace/secret"], "/usr/bin/python3", "/workspace", []),
            (["node", "--eval", "/workspace/secret"], "/usr/bin/node", "/workspace", []),
            (["tool", "/workspace/secret"], "/usr/bin/tool", "/workspace", []),
            (["python3", "https://example.test/secret"], "/usr/bin/python3", "/workspace", [])
        ]
        for (arguments, executable, cwd, expected) in cases {
            XCTAssertEqual(ProcessStartupPaths.paths(arguments: arguments, executable: executable, cwd: cwd), expected)
        }
    }
}
