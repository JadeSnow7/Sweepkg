import Foundation

public struct SystemActivitySample: Encodable, Sendable {
    public var index: Int
    public var observedAt: String
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var processes: [ObservedResourceProcess]
    public var memory: SystemMemoryObservation?
}

public struct SystemActivityInterval: Encodable, Sendable {
    public var fromSample: Int
    public var toSample: Int
    public var pid: Int32
    public var startedAt: String?
    public var fromObservedAt: String
    public var toObservedAt: String
    public var elapsedNanoseconds: UInt64?
    public var cpuPercent: Double?
    public var rssDeltaBytes: Int64?
    public var readDeltaBytes: UInt64?
    public var writtenDeltaBytes: UInt64?
    public var readBytesPerSecond: Double?
    public var writtenBytesPerSecond: Double?
    public var gaps: [ResourceReportGap] = []
}

public struct SystemActivitySampling: Encodable, Sendable {
    public var requestedSamples: Int
    // Complete frames only; partial observations remain available with their per-metric gaps.
    public var successfulSamples: Int
    public var intervalMilliseconds: UInt64
    public var startedAt: String
    public var endedAt: String
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var samples: [SystemActivitySample]?
    public var intervals: [SystemActivityInterval]?

    static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    static func validRequest(samples: Int, intervalMilliseconds: UInt64) -> Bool {
        guard samples > 0, intervalMilliseconds > 0 else { return false }
        let nanos = intervalMilliseconds.multipliedReportingOverflow(by: 1_000_000)
        return !nanos.overflow && !UInt64(samples - 1).multipliedReportingOverflow(by: nanos.partialValue).overflow
    }

    // Never skip a missing sample: only immediately adjacent observations are comparable.
    static func intervals(from previous: SystemActivitySample, to current: SystemActivitySample, pids: [Int32]) -> [SystemActivityInterval] {
        let beforeByPID = Dictionary(uniqueKeysWithValues: previous.processes.map { ($0.pid, $0) })
        let afterByPID = Dictionary(uniqueKeysWithValues: current.processes.map { ($0.pid, $0) })
        return pids.map { pid in
            let before = beforeByPID[pid]
            let after = afterByPID[pid]
            var interval = SystemActivityInterval(fromSample: previous.index, toSample: current.index, pid: pid,
                fromObservedAt: before?.observedAt ?? previous.observedAt, toObservedAt: after?.observedAt ?? current.observedAt)
            func gap(_ code: String, _ metric: String, _ reason: String) -> ResourceReportGap {
                .init(code: code, subject: "sample:\(previous.index)-\(current.index)/pid:\(pid)/\(metric)", reason: reason)
            }
            guard let before, let after else {
                interval.gaps.append(gap("process_observation_missing", "identity", "Process was not observed at both interval boundaries."))
                return interval
            }
            guard before.startedAt == after.startedAt else {
                interval.gaps.append(gap("process_identity_changed", "identity", "PID start identity changed; counters belong to different processes."))
                return interval
            }
            interval.startedAt = before.startedAt
            guard after.monotonicNanoseconds > before.monotonicNanoseconds else {
                interval.gaps.append(gap("elapsed_time_invalid", "time", "Monotonic elapsed time was not positive; interval metrics were discarded."))
                return interval
            }
            let elapsed = after.monotonicNanoseconds - before.monotonicNanoseconds
            interval.elapsedNanoseconds = elapsed
            func delta(_ first: UInt64?, _ second: UInt64?, _ metric: String) -> UInt64? {
                guard let first, let second else {
                    interval.gaps.append(gap("metric_unavailable", metric, "Metric was missing at an interval boundary."))
                    return nil
                }
                guard second >= first else {
                    interval.gaps.append(gap("counter_reset", metric, "Cumulative counter decreased; no delta or rate was computed."))
                    return nil
                }
                return second - first
            }
            if let cpu = delta(before.cpuNanoseconds, after.cpuNanoseconds, "cpu") {
                interval.cpuPercent = Double(cpu) / Double(elapsed) * 100
            }
            if let first = before.rssBytes, let second = after.rssBytes {
                let magnitude = first > second ? first - second : second - first
                if let signed = Int64(exactly: magnitude) { interval.rssDeltaBytes = second >= first ? signed : -signed }
                else { interval.gaps.append(gap("rss_delta_overflow", "rss", "Resident memory change cannot be represented as signed bytes.")) }
            } else { interval.gaps.append(gap("metric_unavailable", "rss", "Resident memory was missing at an interval boundary.")) }
            interval.readDeltaBytes = delta(before.readBytes, after.readBytes, "read")
            interval.writtenDeltaBytes = delta(before.writtenBytes, after.writtenBytes, "written")
            interval.readBytesPerSecond = interval.readDeltaBytes.map { Double($0) / Double(elapsed) * 1_000_000_000 }
            interval.writtenBytesPerSecond = interval.writtenDeltaBytes.map { Double($0) / Double(elapsed) * 1_000_000_000 }
            return interval
        }
    }
}

extension SystemResourceInspector {
    public func activity(root: String, pids: [Int32]? = nil, samples: Int, intervalMilliseconds: UInt64) async throws -> SystemResourceDocument {
        guard SystemActivitySampling.validRequest(samples: samples, intervalMilliseconds: intervalMilliseconds) else { throw ProjectInspectionError.invalidScope }
        let listing = try ProjectInspector().list(root: root)
        var frames = [SystemActivitySample]()
        var intervals = [SystemActivityInterval]()
        var allGaps = [ResourceReportGap]()
        var report: SystemResourceDocument?
        var evidence = [ResourceReportEvidence]()
        let startedAt = SystemActivitySampling.timestamp()
        for index in 0..<samples {
            if index > 0 { try await Task.sleep(nanoseconds: intervalMilliseconds * 1_000_000) }
            var document = try await collect(root: root, pids: pids, port: nil, protocolName: nil, resourceRoots: [], listing: listing)
            // Evidence belongs to one observation; preserving the prefix prevents cross-frame aliasing.
            func reference(_ id: String) -> String { "s\(index + 1)-" + id }
            document.evidence = document.evidence?.map { item in
                var item = item
                item.id = reference(item.id)
                return item
            }
            document.processes = document.processes?.map { process in
                var process = process
                process.evidenceRefs = process.evidenceRefs.map(reference)
                return process
            }
            document.bindings = document.bindings?.map { binding in
                var binding = binding
                binding.evidenceRefs = binding.evidenceRefs.map(reference)
                return binding
            }
            evidence += document.evidence ?? []
            let frame = SystemActivitySample(index: index + 1, observedAt: document.generatedAt, coverage: document.coverage,
                gaps: document.gaps, processes: document.processes ?? [], memory: document.memory)
            if let previous = frames.last {
                let ids = Set(pids ?? (previous.processes.map(\.pid) + frame.processes.map(\.pid)))
                let changes = SystemActivitySampling.intervals(from: previous, to: frame, pids: ids.sorted())
                intervals += changes
                allGaps += changes.flatMap(\.gaps)
            }
            allGaps += frame.gaps.map { .init(code: $0.code, subject: "sample:\(index + 1)/" + $0.subject, reason: $0.reason) }
            frames.append(frame)
            report = document
            if document.coverage == "unavailable" { break }
        }
        var result = report!
        let coverage = frames.allSatisfy { $0.coverage == "unavailable" } ? "unavailable" : allGaps.isEmpty ? "complete" : "partial"
        allGaps.sort { ($0.subject, $0.code) < ($1.subject, $1.code) }
        result.evidence = evidence
        result.coverage = coverage
        result.gaps = allGaps
        result.summary.gapCount = allGaps.count
        result.sampling = .init(requestedSamples: samples, successfulSamples: frames.filter { $0.coverage == "complete" }.count,
            intervalMilliseconds: intervalMilliseconds, startedAt: startedAt, endedAt: frames.last!.observedAt,
            coverage: coverage, gaps: allGaps, samples: frames, intervals: intervals)
        result.nextQuery.insert(contentsOf: ["--samples", String(samples), "--interval-ms", String(intervalMilliseconds)], at: result.nextQuery.count - 1)
        return result
    }
}
