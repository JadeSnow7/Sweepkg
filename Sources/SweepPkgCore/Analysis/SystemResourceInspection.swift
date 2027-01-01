import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct SystemResourceScope: Encodable, Sendable {
    public var target = "host"
    public var root: String?
    public var pids: [Int32]?
    public var resourceRoots: [String]?
    public var visibility: String
    public var port: Int?
    public var `protocol`: String?
}

public struct ObservedPortBinding: Encodable, Sendable, Hashable {
    public var pid: Int32
    public var `protocol`: String
    public var address: String
    public var port: Int
    public var state: String
    public var startedAt: String?
    public var evidenceRefs: [String] = []
}

public struct ObservedResourceProcess: Encodable, Sendable {
    public var pid: Int32
    public var startedAt: String
    public var observedAt: String
    public var rssBytes: UInt64?
    public var cpuNanoseconds: UInt64?
    public var readBytes: UInt64?
    public var writtenBytes: UInt64?
    public var projects: [String]
    public var ownership: String
    public var resourceReferences: [String]
    public var evidenceRefs: [String]
    public var stopRisk: String
    public var automaticStopAllowed = false
    // Sampling uses the monotonic clock; it is not a wall-clock timestamp in the JSON contract.
    var monotonicNanoseconds: UInt64 = 0
    enum CodingKeys: String, CodingKey {
        case pid, startedAt, observedAt, rssBytes, cpuNanoseconds, readBytes, writtenBytes
        case projects, ownership, resourceReferences, evidenceRefs, stopRisk, automaticStopAllowed
    }
}

public struct SystemResourceSummary: Encodable, Sendable {
    public var issueCount: Int
    public var blockerCount = 0
    public var gapCount: Int
    public var processCount: Int
    public var bindingCount: Int
    public var exclusiveCount: Int
    public var sharedCount: Int
    public var unattributedCount: Int
}

public struct SystemMemoryObservation: Encodable, Sendable {
    public var observedAt: String
    public var summary: MemorySummary
    public var breakdown: MemoryBreakdown?
}

public struct SystemResourceDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public var kind: String
    public var generatedAt: String
    public let tool = ToolInfo()
    public var scope: SystemResourceScope
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: SystemResourceSummary
    public var blockerCodes: [String] = []
    public var nextQuery: [String]
    public var memory: SystemMemoryObservation?
    public var processes: [ObservedResourceProcess]?
    public var bindings: [ObservedPortBinding]?
    public var evidence: [ResourceReportEvidence]?
    public var findings: [ResourceReportFinding]?
    public var sampling: SystemActivitySampling?

    public func summarized() -> Self {
        var result = self
        result.processes = nil
        result.bindings = nil
        result.evidence = nil
        result.findings = nil
        result.memory?.breakdown = nil
        result.sampling?.samples = nil
        result.sampling?.intervals = nil
        return result
    }
}

// Raw paths and arguments exist only within this collection, never in the public report.
struct NativeProcessObservation {
    var cwd: String?
    var executable: String?
    var files: [String] = []
    var arguments: [String] = []
    var rss: UInt64?
    var cpu: UInt64?
    var read: UInt64?
    var written: UInt64?
    var bindings: [ObservedPortBinding] = []
    var gaps: [ResourceReportGap] = []
}

public struct SystemResourceInspector: Sendable {
    public init() {}

    public func activity(root: String, pids: [Int32]? = nil, resourceRoots: [String] = []) async throws -> SystemResourceDocument {
        try await collect(root: root, pids: pids, port: nil, protocolName: nil, resourceRoots: resourceRoots)
    }

    public func port(_ port: Int, protocolName: String = "tcp", root: String? = nil, pids: [Int32]? = nil, resourceRoots: [String] = []) async throws -> SystemResourceDocument {
        guard (1...65535).contains(port), ["tcp", "udp"].contains(protocolName) else { throw ProjectInspectionError.invalidScope }
        return try await collect(root: root, pids: pids, port: port, protocolName: protocolName, resourceRoots: resourceRoots)
    }

    func collect(root: String?, pids requested: [Int32]?, port: Int?, protocolName: String?, resourceRoots: [String], listing cachedListing: ProjectListingDocument? = nil) async throws -> SystemResourceDocument {
        guard requested?.isEmpty != true, requested?.allSatisfy({ $0 > 0 }) != false else { throw ProjectInspectionError.invalidScope }
        let verifiedResources = try resourceRoots.map { path -> String in
            guard !path.isEmpty, !path.utf8.contains(0), let canonical = canonicalPath(path) else { throw ProjectInspectionError.invalidScope }
            return canonical
        }.sorted()
        let listing = try cachedListing ?? root.map { try ProjectInspector().list(root: $0) }
        let scopeRoot = listing?.scope.root
        let pids = requested.map { Array(Set($0)).sorted() }
        var gaps = listing?.gaps ?? []
        var unavailable = listing?.coverage == "unavailable"
        let visible: [Int32]
        if unavailable { visible = [] }
        else if let pids { visible = pids }
        else {
            do { visible = try NativeResourceProbe.pids() }
            catch {
                visible = []
                unavailable = true
                gaps.append(.init(code: "process_list_unavailable", subject: "host", reason: "Visible process identifiers could not be enumerated."))
            }
        }
        var memory: SystemMemoryObservation?
        if port == nil {
            do {
                let snapshot = try await MemoryMonitor().snapshot(top: 0)
                memory = .init(observedAt: cachedListing == nil ? snapshot.generatedAt : SystemActivitySampling.timestamp(), summary: snapshot.summary, breakdown: snapshot.breakdown)
                for _ in snapshot.warnings { gaps.append(.init(code: "system_memory_partial", subject: "memory", reason: "A system memory metric could not be read.")) }
            } catch { gaps.append(.init(code: "system_memory_unavailable", subject: "memory", reason: "System memory could not be read.")) }
        }
        var processes = [ObservedResourceProcess]()
        var bindings = [ObservedPortBinding]()
        var evidence = [ResourceReportEvidence]()
        let projectRoots = (listing?.projects ?? []).map(\.root).sorted()
        for pid in visible {
            let subject = String(pid)
            guard let before = NativeResourceProbe.identity(pid) else {
                gaps.append(.init(code: NativeResourceProbe.identityFailureCode(), subject: subject, reason: "Process exited, access was denied, or its start identity could not be read."))
                continue
            }
            let raw = NativeResourceProbe.read(pid, includeMetrics: port == nil, includePaths: root != nil || !verifiedResources.isEmpty)
            let monotonic = DispatchTime.now().uptimeNanoseconds
            let observedAt = cachedListing == nil ? SweepPkgJSON.timestamp() : SystemActivitySampling.timestamp()
            guard let after = NativeResourceProbe.identity(pid), after == before else {
                gaps.append(.init(code: "process_changed", subject: subject, reason: "Process exited or its start identity changed during collection; observations were discarded."))
                continue
            }
            gaps += raw.gaps
            let matchingBindings = Array(Set(raw.bindings.filter { port == nil || ($0.port == port && $0.protocol == protocolName) }))
                .sorted { ($0.protocol, $0.address, $0.port) < ($1.protocol, $1.address, $1.port) }
            if port != nil && matchingBindings.isEmpty { continue }
            var associated = Set<String>()
            var refs = [String]()
            for var binding in matchingBindings {
                let id = "e\(evidence.count + 1)"
                evidence.append(.init(id: id, basis: "observed", source: "socket_descriptor",
                    value: "PID \(pid) started \(before) · \(binding.protocol) \(binding.address):\(binding.port) \(binding.state)", observedAt: observedAt))
                binding.startedAt = before
                binding.evidenceRefs = [id]
                bindings.append(binding)
                refs.append(id)
            }
            var resources = Set<String>()
            var clues: [(String, String)] = []
            if let cwd = raw.cwd { clues.append(("working_directory", cwd)) }
            if let executable = raw.executable { clues.append(("executable_path", executable)) }
            clues += raw.files.map { ("open_file", $0) }
            clues += ProcessStartupPaths.paths(arguments: raw.arguments, executable: raw.executable, cwd: raw.cwd).map { ("startup_path", $0) }
            for (source, path) in clues {
                guard scopeRoot != nil || !verifiedResources.isEmpty, let canonical = Self.verifiedPath(path) else { continue }
                var values = Set<String>()
                for resource in verifiedResources where containsPath(resource, canonical) {
                    resources.insert(resource)
                    values.insert(resource)
                }
                if let scopeRoot, containsPath(scopeRoot, canonical) {
                    if let cache = Self.npxRoot(canonical), containsPath(scopeRoot, cache) {
                        resources.insert(cache)
                        values.insert(cache)
                    }
                    // Nesting alone does not imply shared ownership.
                    if let project = projectRoots.filter({ containsPath($0, canonical) }).max(by: { $0.count < $1.count }) {
                        associated.insert(project)
                        values.insert(project)
                    }
                }
                for value in values.sorted() where !evidence.contains(where: { $0.source == source && $0.value == value && refs.contains($0.id) }) {
                    let id = "e\(evidence.count + 1)"
                    evidence.append(.init(id: id, basis: "observed", source: source, value: value, observedAt: observedAt))
                    refs.append(id)
                }
            }
            let ownership = associated.count > 1 ? "shared" : associated.isEmpty ? "unattributed" : "exclusive"
            let risk = ownership == "shared" ? "Shared project use; stopping can interrupt other users." : ownership == "unattributed" ? "Project ownership is unknown." : "Project association does not establish who depends on this process."
            processes.append(.init(pid: pid, startedAt: before, observedAt: observedAt, rssBytes: raw.rss,
                cpuNanoseconds: raw.cpu, readBytes: raw.read, writtenBytes: raw.written, projects: associated.sorted(), ownership: ownership,
                resourceReferences: resources.sorted(), evidenceRefs: refs, stopRisk: risk, monotonicNanoseconds: monotonic))
        }
        bindings = Array(Set(bindings)).sorted {
            if $0.pid != $1.pid { return $0.pid < $1.pid }
            if $0.protocol != $1.protocol { return $0.protocol < $1.protocol }
            if $0.address != $1.address { return $0.address < $1.address }
            return $0.port < $1.port
        }
        gaps.sort { ($0.subject, $0.code) < ($1.subject, $1.code) }
        let coverage = unavailable ? "unavailable" : gaps.isEmpty ? "complete" : "partial"
        var query = ["sweep-pkg", "system", port == nil ? "activity" : "port"]
        if let port { query += [String(port), "--protocol", protocolName!] }
        if let scopeRoot { query += ["--root", scopeRoot] }
        for pid in pids ?? [] { query += ["--pid", String(pid)] }
        query += ["--json"]
        let kind: String = port == nil ? "system_activity" : "system_port"
        let generatedAt: String = cachedListing == nil ? SweepPkgJSON.timestamp() : SystemActivitySampling.timestamp()
        let scope: SystemResourceScope = SystemResourceScope(root: scopeRoot, pids: pids,
            resourceRoots: verifiedResources.isEmpty ? nil : verifiedResources,
            visibility: pids == nil ? "all_visible_processes" : "explicit_pids", port: port, protocol: protocolName)
        let exclusiveCount: Int = processes.filter { $0.ownership == "exclusive" }.count
        let sharedCount: Int = processes.filter { $0.ownership == "shared" }.count
        let unattributedCount: Int = processes.filter { $0.ownership == "unattributed" }.count
        let summary: SystemResourceSummary = SystemResourceSummary(
            issueCount: 0, gapCount: gaps.count, processCount: processes.count, bindingCount: bindings.count,
            exclusiveCount: exclusiveCount, sharedCount: sharedCount, unattributedCount: unattributedCount)
        return SystemResourceDocument(kind: kind, generatedAt: generatedAt, scope: scope,
            coverage: coverage, gaps: gaps, summary: summary, nextQuery: query, memory: memory,
            processes: processes, bindings: bindings, evidence: evidence, findings: [])
    }

    // Resolve even a removed entry script through its existing ancestor. Never preserve a lexical alias across a symlink.
    static func verifiedPath(_ input: String) -> String? {
        guard input.hasPrefix("/"), !input.utf8.contains(0) else { return nil }
        var path = input
        var suffix = [String]()
        while canonicalPath(path) == nil {
            var info = stat()
            if lstat(path, &info) == 0 || errno != ENOENT { return nil }
            guard let separator = path.lastIndex(of: "/"), path != "/" else { return nil }
            let component = String(path[path.index(after: separator)...])
            guard !component.isEmpty, component != ".", component != ".." else { return nil }
            suffix.insert(component, at: 0)
            path = separator == path.startIndex ? "/" : String(path[..<separator])
        }
        guard let base = canonicalPath(path) else { return nil }
        return suffix.reduce(base) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
    }

    private static func npxRoot(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let index = parts.firstIndex(of: "_npx"), index + 1 < parts.count else { return nil }
        return "/" + parts.prefix(index + 2).joined(separator: "/")
    }
}

// Only the runtime's entry script is a path clue. Later arguments may be credentials, URLs, or arbitrary text.
enum ProcessStartupPaths {
    static func paths(arguments: [String], executable: String?, cwd: String?) -> [String] {
        guard let executable, !arguments.isEmpty else { return [] }
        let name = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        guard name.hasPrefix("python") || ["node", "nodejs", "ruby", "perl", "swift", "bash", "sh", "zsh"].contains(name) else { return [] }
        let flags: Set<String> = ["-I", "-S", "-s", "-u", "-B", "-E", "-O", "-OO", "--no-warnings"]
        var remaining = Array(arguments.dropFirst())
        while let value = remaining.first, flags.contains(value) { remaining.removeFirst() }
        guard let value = remaining.first, !value.hasPrefix("-"), !value.contains("://"), !value.contains("="), !value.utf8.contains(0) else { return [] }
        if value.hasPrefix("/") { return [value] }
        guard let cwd else { return [] }
        return [URL(fileURLWithPath: cwd).appendingPathComponent(value).path]
    }
}
