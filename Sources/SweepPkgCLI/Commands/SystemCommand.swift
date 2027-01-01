import ArgumentParser
import SweepPkgCore

struct SystemCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "system", abstract: "Read process activity and port bindings.", subcommands: [SystemActivityCommand.self, SystemPortCommand.self])
}

struct SystemReadOptions: ParsableArguments {
    @Option(name: .long, help: "Limit collection to these positive process IDs; repeat for more processes.") var pid: [Int32] = []
    @Flag(help: "Omit detailed arrays, retaining scope, coverage, counts and next query.") var summary = false
    @Flag(help: "Display the complete report, then return 1 for partial coverage.") var strict = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        guard pid.allSatisfy({ $0 > 0 }) else { throw ValidationError("--pid must be a positive process ID.") }
    }

    func output(_ document: SystemResourceDocument) throws {
        let report = summary ? document.summarized() : document
        if display.json { try CLIOutput.json(report) }
        else {
            var lines = ["\(report.kind) · \(report.coverage) · read-only", "Scope \(report.scope.visibility)\(report.scope.root.map { " · " + $0 } ?? "")",
                         "Processes \(report.summary.processCount), bindings \(report.summary.bindingCount), exclusive \(report.summary.exclusiveCount), shared \(report.summary.sharedCount), unattributed \(report.summary.unattributedCount)",
                         "Issues \(report.summary.issueCount), blockers \(report.summary.blockerCount), gaps \(report.summary.gapCount)", "Observed \(report.generatedAt)"]
            if let memory = report.memory { lines.append("System memory available \(memory.summary.availableBytes) bytes of \(memory.summary.totalBytes)") }
            if let sampling = report.sampling {
                lines.append("Window \(sampling.startedAt) to \(sampling.endedAt) · complete samples \(sampling.successfulSamples)/\(sampling.requestedSamples) · \(sampling.coverage)")
                for sample in sampling.samples ?? [] {
                    if let memory = sample.memory {
                        lines.append("Sample \(sample.index) observed \(sample.observedAt) · system memory available \(memory.summary.availableBytes) bytes of \(memory.summary.totalBytes)")
                    }
                }
                for interval in sampling.intervals ?? [] {
                    lines.append("Samples \(interval.fromSample)-\(interval.toSample) · PID \(interval.pid) started \(interval.startedAt ?? "unknown") · \(interval.fromObservedAt) to \(interval.toObservedAt) · elapsed \(interval.elapsedNanoseconds.map(String.init) ?? "unknown") ns · CPU \(interval.cpuPercent.map { String($0) } ?? "unknown")% (one core = 100%) · resident RSS change \(interval.rssDeltaBytes.map(String.init) ?? "unknown") bytes · read \(interval.readDeltaBytes.map(String.init) ?? "unknown") bytes (\(interval.readBytesPerSecond.map { String($0) } ?? "unknown") bytes/s) · written \(interval.writtenDeltaBytes.map(String.init) ?? "unknown") bytes (\(interval.writtenBytesPerSecond.map { String($0) } ?? "unknown") bytes/s)")
                }
            }
            for process in report.processes ?? [] {
                lines.append("PID \(process.pid) started \(process.startedAt) · \(process.ownership) · RSS \(process.rssBytes.map(String.init) ?? "unknown") bytes")
                lines.append("  CPU cumulative \(process.cpuNanoseconds.map(String.init) ?? "unknown") ns, read \(process.readBytes.map(String.init) ?? "unknown") bytes, written \(process.writtenBytes.map(String.init) ?? "unknown") bytes")
                lines.append("  Stop risk: \(process.stopRisk) Automatic stop is not authorized.")
                lines += process.projects.map { "  Project " + $0 }
                lines += process.resourceReferences.map { "  Resource " + $0 }
            }
            for binding in report.bindings ?? [] { lines.append("\(binding.protocol) \(binding.address):\(binding.port) \(binding.state) · PID \(binding.pid)") }
            lines += (report.evidence ?? []).map { "Evidence \($0.id) \($0.source) \($0.value ?? "")" }
            lines += report.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            if report.summary.bindingCount == 0 && report.kind == "system_port" {
                lines.append(report.coverage == "complete" ? "No matching binding in this visible scope at the observation time; future binding availability is not guaranteed." : "No binding observed; incomplete coverage cannot establish that the port is unused.")
            }
            lines.append("Next query " + report.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || (strict && document.coverage == "partial") { throw ExitCode.failure }
    }
}

struct SystemActivityCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "activity", abstract: "Observe process and system-memory snapshots within a project root.", discussion: "Uses all visible processes unless --pid is given. RSS is resident memory, not exclusive physical memory. CPU and I/O values are cumulative counters; one snapshot cannot establish a trend. Use --samples and --interval-ms together for continuous sampling; CPU 100% means one core. A successful sample has complete coverage; missing process or metric observations remain gaps. Read-only: no signals are sent.")
    @Option(help: "Required project discovery boundary.", completion: .directory) var root: String
    @Option(help: "Positive sample count; requires --interval-ms. Omit both for a single snapshot.") var samples: Int?
    @Option(name: .long, help: "Positive milliseconds between samples; requires --samples.") var intervalMs: UInt64?
    @OptionGroup var options: SystemReadOptions

    func validate() throws {
        guard (samples == nil) == (intervalMs == nil), samples.map({ $0 > 0 }) ?? true,
              intervalMs.map({ value in
                  let nanos = value.multipliedReportingOverflow(by: 1_000_000)
                  return value > 0 && !nanos.overflow && !UInt64((samples ?? 1) - 1).multipliedReportingOverflow(by: nanos.partialValue).overflow
              }) ?? true else {
            throw ValidationError("--samples and --interval-ms must be supplied together as positive integers within the supported range.")
        }
    }

    func run() async throws {
        let document: SystemResourceDocument
        do {
            let inspector = SystemResourceInspector()
            let pids = options.pid.isEmpty ? nil : options.pid
            if let samples, let intervalMs {
                document = try await inspector.activity(root: root, pids: pids, samples: samples, intervalMilliseconds: intervalMs)
            } else { document = try await inspector.activity(root: root, pids: pids) }
        }
        catch is ProjectInspectionError { throw ValidationError("Invalid project root or process scope.") }
        try options.output(document)
    }
}

struct SystemPortCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "port", abstract: "Observe all visible TCP listeners or UDP bindings for a port.", discussion: "Default protocol is TCP. Project association requires --root. Unless --pid is given, all visible processes are inspected. Read-only: no signals are sent.")
    @Argument(help: "Port number from 1 through 65535.") var port: Int
    @Option(name: .customLong("protocol"), help: "tcp or udp (UDP reports bindings).") var protocolName = "tcp"
    @Option(help: "Optional project discovery boundary.", completion: .directory) var root: String?
    @OptionGroup var options: SystemReadOptions

    func validate() throws {
        guard (1...65535).contains(port) else { throw ValidationError("Port must be from 1 through 65535.") }
        guard ["tcp", "udp"].contains(protocolName) else { throw ValidationError("Protocol must be tcp or udp.") }
    }

    func run() async throws {
        let document: SystemResourceDocument
        do { document = try await SystemResourceInspector().port(port, protocolName: protocolName, root: root, pids: options.pid.isEmpty ? nil : options.pid) }
        catch is ProjectInspectionError { throw ValidationError("Invalid project root or process scope.") }
        try options.output(document)
    }
}
