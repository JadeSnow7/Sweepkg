import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum TaskInspectionError: LocalizedError {
    case invalidRecord, invalidOutput, writeFailed, baselineTooLarge, targetIdentityUnavailable
    public var errorDescription: String? {
        switch self {
        case .invalidRecord: "Task evidence is unreadable, invalid, inconsistent, or unsupported."
        case .invalidOutput: "Task output must be a new independent file outside the project, worktree, and requested root."
        case .targetIdentityUnavailable: "The host identity cannot be verified; task observation was not started."
        case .baselineTooLarge: "Task baseline exceeds the supported 64 MiB limit; no evidence file was created."
        case .writeFailed: "Task evidence could not be written exclusively; the destination must not exist and its parent must be writable."
        }
    }
}

public struct TaskFileIdentity: Codable, Equatable, Sendable {
    public var path: String
    public var device: UInt64
    public var inode: UInt64
    public var created: String
    public var digest: String?
}

public struct TaskObservationItem: Codable, Equatable, Sendable {
    public var id: String
    public var category: String
    public var source: String
    public var value: String
    public var fingerprint: String
}

public struct TaskObservation: Codable, Sendable {
    public var observedAt: String
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var identities: [TaskFileIdentity]
    public var environmentIdentities: [TaskFileIdentity]
    public var fileGaps: [ResourceReportGap]
    public var footprintBytes: Int64?
    public var completeCategories: [String]
    public var items: [TaskObservationItem]
}

public struct TaskBudget: Codable, Sendable {
    public var limitBytes: Int64?
    public var growthBytes: Int64?
    public var status: String
}

public struct TaskChange: Codable, Sendable {
    public var id: String
    public var category: String
    public var source: String
    public var before: TaskObservationItem?
    public var after: TaskObservationItem?
    public var attribution: String
    public var evidenceRefs: [String]
    public var suggestedAction: String
}

public struct TaskRecordSummary: Codable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var changeCount: Int
    public var confirmedCount: Int
}

public struct TaskRecordDocument: Codable, Sendable {
    public var schemaVersion = 2
    public var kind: String
    public var generatedAt: String
    public var tool = ToolInfo()
    public var taskID: String
    public var hostIdentity: String
    public var scope: ResourceReportScope
    public var pids: [Int32]?
    public var projectRoot: String
    public var worktreeRoot: String?
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: TaskRecordSummary
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public var budget: TaskBudget
    public var baseline: TaskObservation?
    public var current: TaskObservation?
    public var baselineSHA256: String?
    public var integritySHA256: String?
    public var comparability: String
    public var changes: [TaskChange]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?

    public func summarized() -> Self {
        var value = self
        value.baseline = nil; value.current = nil; value.changes = nil
        value.findings = nil; value.evidence = nil; value.integritySHA256 = nil
        return value
    }
}

// The digest is supplied independently by the controller, never extracted from this untrusted file.
// One receipt covers one exact observation transition; it cannot claim an entire project or PID.
private struct TaskControllerReceipt: Decodable {
    var schemaVersion: Int
    var kind: String
    var taskID: String
    var target: String
    var baselineSHA256: String
    var operation: String
    var result: String
    var observedAt: String
    var changeID: String
    var beforeFingerprint: String?
    var afterFingerprint: String?
}

public struct TaskInspector: Sendable {
    public init() {}

    public func begin(project: String, root: String? = nil, id: String, output: String,
                      pids: [Int32]? = nil, budgetBytes: Int64? = nil) async throws -> TaskRecordDocument {
        guard !id.isEmpty, id.utf8.count <= 256, !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              budgetBytes.map({ $0 > 0 }) != false, pids?.isEmpty != true, pids?.allSatisfy({ $0 > 0 }) != false else {
            throw ProjectInspectionError.invalidScope
        }
        let targetIdentity = try hostIdentity()
        let projectReport = try ProjectInspector().inspect(path: project, root: root)
        let projectRoot = projectReport.projects?.first?.root ?? projectReport.scope.path
        let worktree = projectReport.projects?.first?.worktreeRoot
        // Check the destination before collection, and recheck its anchored parent before creating it.
        try TaskFiles.validateOutput(output, scope: projectReport.scope, project: projectRoot, worktree: worktree)
        let observation = try await observe(projectReport: projectReport, pids: pids)
        var gaps = observation.gaps
        gaps.append(independenceGap(projectRoot))
        var document = TaskRecordDocument(kind: "task_baseline", generatedAt: timestamp(), taskID: id,
            hostIdentity: targetIdentity, scope: projectReport.scope, pids: pids.map { Array(Set($0)).sorted() },
            projectRoot: projectRoot, worktreeRoot: worktree, coverage: observation.coverage == "unavailable" ? "unavailable" : "partial",
            gaps: gaps, summary: .init(issueCount: 0, blockerCount: 0, gapCount: gaps.count, changeCount: 0, confirmedCount: 0),
            blockerCodes: [], nextQuery: ["sweep-pkg", "task", "inspect", URL(fileURLWithPath: output).path, "--json"],
            budget: .init(limitBytes: budgetBytes, growthBytes: observation.footprintBytes == nil ? nil : 0,
                          status: budgetBytes == nil ? "not_requested" : observation.footprintBytes == nil ? "unknown" : "within"),
            baseline: observation, comparability: "baseline", changes: [], findings: [], evidence: [])
        document.integritySHA256 = try checksum(document)
        try TaskFiles.write(document, output: output, scope: document.scope, project: projectRoot, worktree: worktree)
        return document
    }

    public func inspect(baseline path: String, output: String? = nil, beforeSnapshot: String? = nil,
                        afterSnapshot: String? = nil, receipts: [String] = [], receiptSHA256: [String] = []) async throws -> TaskRecordDocument {
        guard (beforeSnapshot == nil) == (afterSnapshot == nil), receiptSHA256.allSatisfy(validDigest) else { throw TaskInspectionError.invalidRecord }
        let data = try TaskFiles.read(path, maximum: 67_108_864)
        let baseline: TaskRecordDocument
        do { baseline = try JSONDecoder().decode(TaskRecordDocument.self, from: data) }
        catch { throw TaskInspectionError.invalidRecord }
        try validate(baseline)
        let base = baseline.baseline!
        guard let baselineLocation = canonicalPath(URL(fileURLWithPath: path).deletingLastPathComponent().path),
              !containsPath(baseline.scope.root, baselineLocation), !containsPath(baseline.projectRoot, baselineLocation),
              baseline.worktreeRoot.map({ !containsPath($0, baselineLocation) }) != false else { throw TaskInspectionError.invalidRecord }
        if let output { try TaskFiles.validateOutput(output, scope: baseline.scope, project: baseline.projectRoot, worktree: baseline.worktreeRoot, identities: base.identities) }
        var document = baseline
        document.kind = output == nil ? "task_inspection" : "task_report"
        document.generatedAt = timestamp(); document.integritySHA256 = nil
        document.baselineSHA256 = digest(data)
        document.nextQuery = ["sweep-pkg", "task", "inspect", URL(fileURLWithPath: path).path]
        if let beforeSnapshot, let afterSnapshot { document.nextQuery += ["--before-snapshot", beforeSnapshot, "--after-snapshot", afterSnapshot] }
        for receipt in receipts { document.nextQuery += ["--receipt", receipt] }
        for pin in receiptSHA256 { document.nextQuery += ["--receipt-sha256", pin] }
        document.nextQuery += ["--json"]
        document.gaps = []
        document.changes = []; document.evidence = []; document.findings = []
        document.comparability = "comparable"
        let current: TaskObservation?
        let hostMatches: Bool
        do { hostMatches = baseline.hostIdentity == (try hostIdentity()) }
        catch TaskInspectionError.targetIdentityUnavailable { hostMatches = false }
        if !hostMatches || baseline.scope.target != "host" {
            current = nil
            document.gaps.append(.init(code: "task_target_incomparable", subject: baseline.taskID, reason: "The original host identity does not match or cannot be verified; no target observation was attempted."))
        } else if !identitiesMatch(base.identities, boundary: baseline.scope.root) {
            current = nil
            document.gaps.append(.init(code: "task_identity_incomparable", subject: baseline.projectRoot, reason: "The original scope, project or worktree identity changed or cannot be verified; no replacement project was scanned."))
        } else {
            let project = try ProjectInspector().inspect(path: baseline.scope.path, root: baseline.scope.root)
            if (project.projects?.first?.root ?? project.scope.path) != baseline.projectRoot || project.projects?.first?.worktreeRoot != baseline.worktreeRoot {
                current = nil
                document.gaps.append(.init(code: "task_scope_incomparable", subject: baseline.projectRoot, reason: "Project or worktree selection changed within the original boundary."))
            } else { current = try await observe(projectReport: project, pids: baseline.pids) }
        }
        document.current = current
        if let current {
            document.gaps += base.gaps + current.gaps
            if base.coverage == "unavailable" || current.coverage == "unavailable" || base.identities != current.identities {
                document.comparability = "incomparable"
                document.gaps.append(.init(code: "task_observation_incomparable", subject: baseline.projectRoot, reason: "A required observation failed or its directory identity changed."))
            } else {
                let changedEnvironments = base.environmentIdentities.filter { !current.environmentIdentities.contains($0) }
                for environment in changedEnvironments {
                    document.gaps.append(.init(code: "task_environment_incomparable", subject: environment.path, reason: "The original environment directory was removed or replaced; package continuity cannot be verified. Other project resources remain comparable."))
                }
                let before = Dictionary(uniqueKeysWithValues: base.items.map { ($0.id, $0) })
                let after = Dictionary(uniqueKeysWithValues: current.items.map { ($0.id, $0) })
                for id in Set(before.keys).union(after.keys).sorted() where before[id] != after[id] {
                    let old = before[id], new = after[id]
                    let category = (new ?? old)!.category
                    if id.hasPrefix("package:"), changedEnvironments.contains(where: { containsPath($0.path, (new ?? old)!.source) }) { continue }
                    // Partial collection cannot establish absence. Preserve observed additions/changes only.
                    let fileFact = id.hasPrefix("file:") || id.hasPrefix("space:")
                    let source = (new ?? old)!.source
                    let beforeComplete = fileFact ? filePathCovered(source, observation: base) : base.completeCategories.contains(category)
                    let afterComplete = fileFact ? filePathCovered(source, observation: current) : current.completeCategories.contains(category)
                    if new == nil && !afterComplete || old == nil && !beforeComplete { continue }
                    let ref = "e\(document.evidence!.count + 1)"
                    document.evidence!.append(.init(id: ref, basis: "observed", source: (new ?? old)!.source,
                        value: "Observed transition \(id)", observedAt: current.observedAt))
                    document.changes!.append(.init(id: id, category: category, source: (new ?? old)!.source,
                        before: old, after: new, attribution: "observed_during_task", evidenceRefs: [ref],
                        suggestedAction: category == "service" || category == "process" ? "Review users and ownership before any stop operation." : "Review this change and its evidence before modifying resources."))
                }
            }
        } else { document.comparability = "incomparable" }
        let growth: Int64?
        if document.comparability == "comparable", let old = base.footprintBytes, let new = current?.footprintBytes {
            let delta = new.subtractingReportingOverflow(old)
            growth = delta.overflow ? nil : delta.partialValue
        } else { growth = nil }
        let limit = baseline.budget.limitBytes
        document.budget = .init(limitBytes: limit, growthBytes: growth,
            status: limit == nil ? "not_requested" : growth == nil ? "unknown" : growth! > limit! ? "exceeded" : growth! == limit! ? "reached" : "within")
        if let beforeSnapshot, let afterSnapshot { try compareSnapshots(beforeSnapshot, afterSnapshot, document: &document) }
        try applyReceipts(receipts, expected: Set(receiptSHA256.map { $0.lowercased() }), document: &document)
        document.gaps.append(independenceGap(baseline.projectRoot))
        document.gaps.sort { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        document.coverage = current == nil ? "unavailable" : document.gaps.isEmpty ? "complete" : "partial"
        let count = document.changes!.count
        document.summary = .init(issueCount: count, blockerCount: 0, gapCount: document.gaps.count, changeCount: count,
                                 confirmedCount: document.changes!.filter { $0.attribution == "confirmed" }.count)
        document.changes!.sort { ($0.source, $0.id) < ($1.source, $1.id) }
        document.findings = document.changes!.map { .init(code: "task_resource_changed", severity: "info", subject: $0.source,
            message: "\($0.category): \($0.attribution)", evidenceRefs: $0.evidenceRefs, suggestedAction: $0.suggestedAction) }.sorted { ($0.subject, $0.code) < ($1.subject, $1.code) }
        if let output { try TaskFiles.write(document, output: output, scope: document.scope, project: document.projectRoot, worktree: document.worktreeRoot) }
        return document
    }

    static func projectActivityProcesses(_ activity: SystemResourceDocument, projectRoot: String, explicitlyScoped: Bool) -> [ObservedResourceProcess] {
        (activity.processes ?? []).filter { explicitlyScoped || $0.projects.contains(projectRoot) }
    }

    private func observe(projectReport project: ProjectInspectionDocument, pids: [Int32]?) async throws -> TaskObservation {
        let observedAt = timestamp()
        let projectRoot = project.projects?.first?.root ?? project.scope.path
        let identities = try captureIdentities(project)
        var environmentIdentities = [TaskFileIdentity]()
        var gaps = project.gaps
        guard project.coverage != "unavailable", !identities.isEmpty else {
            return .init(observedAt: observedAt, coverage: "unavailable", gaps: gaps, identities: identities, environmentIdentities: [], fileGaps: gaps, completeCategories: [], items: [])
        }
        let scan = ProjectSpaceInspector.scan(root: projectRoot, boundary: project.scope.root, initial: project)
        let space = ProjectSpaceInspector.document(scope: project.scope, scanRoot: projectRoot, scan: scan, unavailable: false)
        gaps += space.gaps
        var items = [TaskObservationItem]()
        var completeCategories = [String]()
        if space.spaceAccounting.measurementComplete { completeCategories += ["source", "artifact", "cache", "unknown", "repository", "file"] }
        for entry in scan.entries where entry.info.st_mode & S_IFMT == S_IFREG {
            let info = entry.info
            #if os(Linux)
            let modified = "\(info.st_mtim.tv_sec).\(info.st_mtim.tv_nsec):\(info.st_ctim.tv_sec).\(info.st_ctim.tv_nsec)"
            #else
            let modified = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
            #endif
            items.append(item(id: "file:" + entry.path, category: entry.source.category, source: entry.path,
                value: "device \(info.st_dev); inode \(info.st_ino); size \(info.st_size); allocated \(entry.allocation.allocatedBytes); modified \(modified)"))
        }
        // Reuse the W07 identity-deduplicated stable occupancy. Reclaim estimates are unrelated to a task budget.
        for resource in space.resources ?? [] {
            let value = "allocated bytes \(resource.footprintBytes); path bytes \(resource.pathBytes)"
            items.append(item(id: "space:" + resource.category + ":" + resource.source, category: resource.category,
                              source: resource.source, value: value))
        }
        let environment = try ProjectEnvironmentInspector().inspect(path: project.scope.path, root: project.scope.root)
        gaps += environment.gaps
        for tool in environment.tools ?? [] {
            let value = "command \(tool.name); selected \(tool.selectedPath ?? "unresolved"); version \(tool.version ?? "unknown")"
            items.append(item(id: "command:" + tool.name, category: "environment", source: projectRoot, value: value))
        }
        var inventory = ImpactInventory(files: .init(root: projectRoot), home: FileManager.default.homeDirectoryForCurrentUser.path)
        inventory.scan(projects: project.projects ?? [])
        gaps += inventory.gaps
        if inventory.gaps.isEmpty { completeCategories.append("dependency") }
        for environment in inventory.environments {
            if let identity = identity(environment.root, boundary: project.scope.root), !environmentIdentities.contains(where: { $0.path == identity.path }) { environmentIdentities.append(identity) }
            for package in environment.packages {
                items.append(item(id: "package:" + environment.id + ":" + package.package.name, category: "dependency", source: package.source,
                    value: "\(package.package.providerID) \(package.package.name) \(package.package.version)"))
            }
        }
        let activity = try await SystemResourceInspector().activity(root: projectRoot, pids: pids)
        gaps += activity.gaps.map { gap in
            if pids == nil && Int32(gap.subject) != nil {
                return .init(code: "task_project_activity_partial", subject: projectRoot, reason: "Some visible processes could not be associated with the project; unrelated process details are omitted.")
            }
            return gap
        }
        let selectedProcesses = Self.projectActivityProcesses(activity, projectRoot: projectRoot, explicitlyScoped: pids != nil)
        let selectedPIDs = Set(selectedProcesses.map(\.pid))
        if activity.gaps.filter({ !$0.code.hasPrefix("system_memory_") }).isEmpty { completeCategories += ["process", "service"] }
        for process in selectedProcesses {
            items.append(item(id: "process:\(process.pid):\(process.startedAt)", category: "process", source: "native_process",
                              value: "PID \(process.pid); started \(process.startedAt); project association \(process.projects.joined(separator: ", "))"))
        }
        for port in activity.bindings ?? [] where selectedPIDs.contains(port.pid) {
            items.append(item(id: "service:\(port.pid):\(port.startedAt ?? "unknown"):\(port.protocol):\(port.address):\(port.port)", category: "service", source: "socket_descriptor",
                              value: "PID \(port.pid); started \(port.startedAt ?? "unknown"); \(port.protocol) \(port.address):\(port.port) \(port.state)"))
        }
        guard Set(items.map(\.id)).count == items.count else { throw TaskInspectionError.invalidRecord }
        if !identitiesMatch(identities, boundary: project.scope.root) {
            gaps.append(.init(code: "task_identity_changed", subject: projectRoot, reason: "Directory or worktree identity changed during task observation."))
        }
        return .init(observedAt: observedAt, coverage: gaps.isEmpty ? "complete" : "partial", gaps: gaps,
            identities: identities.sorted { $0.path < $1.path }, environmentIdentities: environmentIdentities.sorted { $0.path < $1.path }, fileGaps: scan.gaps, footprintBytes: space.spaceAccounting.stableFootprintBytes, completeCategories: completeCategories.sorted(), items: items.sorted { $0.id < $1.id })
    }

    private func captureIdentities(_ project: ProjectInspectionDocument) throws -> [TaskFileIdentity] {
        let root = project.projects?.first?.root ?? project.scope.path
        var paths = Set([project.scope.root, project.scope.path, root])
        if let worktree = project.projects?.first?.worktreeRoot { paths.insert(worktree) }
        if let repository = project.projects?.first?.repositoryRoot { paths.insert(repository) }
        for evidence in project.evidence ?? [] where evidence.value == "repository_metadata" { paths.insert(evidence.source) }
        var result = [TaskFileIdentity]()
        for path in paths.sorted() {
            guard containsPath(project.scope.root, path) else { throw TaskInspectionError.invalidRecord }
            guard let identity = identity(path, boundary: project.scope.root) else { continue }
            result.append(identity)
        }
        return result
    }

    private func identity(_ path: String, boundary: String) -> TaskFileIdentity? {
        guard containsPath(boundary, path), canonicalPath(path) == path else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR || info.st_mode & S_IFMT == S_IFREG else { return nil }
        let created: String
        #if os(Linux)
        // Linux stat has no birth time. Device/inode anchors directory continuity; no mutable ctime is used.
        created = "unavailable"
        #else
        created = "\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)"
        #endif
        var hash: String?
        if info.st_mode & S_IFMT == S_IFREG {
            do { hash = digest(try ImpactFiles(root: boundary).read(path, maximum: 65_536)) }
            catch { return nil }
        }
        return .init(path: path, device: FileIdentity(info).dev, inode: FileIdentity(info).ino, created: created, digest: hash)
    }

    private func identitiesMatch(_ identities: [TaskFileIdentity], boundary: String) -> Bool {
        !identities.isEmpty && identities.allSatisfy { identity($0.path, boundary: boundary) == $0 }
    }

    private func validate(_ document: TaskRecordDocument) throws {
        guard document.schemaVersion == 2, document.kind == "task_baseline", !document.taskID.isEmpty, validDigest(document.hostIdentity),
              document.scope.target == "host", document.scope.root.hasPrefix("/"), document.scope.path.hasPrefix("/"),
              containsPath(document.scope.root, document.scope.path), containsPath(document.scope.root, document.projectRoot),
              document.worktreeRoot.map({ containsPath(document.scope.root, $0) }) != false,
              document.pids?.isEmpty != true, document.pids?.allSatisfy({ $0 > 0 }) != false,
              document.budget.limitBytes.map({ $0 > 0 }) != false,
              let base = document.baseline, !base.identities.isEmpty,
              base.identities.contains(where: { $0.path == document.scope.root }),
              base.identities.contains(where: { $0.path == document.projectRoot }),
              Set(base.identities.map(\.path)).count == base.identities.count,
              Set(base.items.map(\.id)).count == base.items.count,
              base.items.allSatisfy({ validDigest($0.fingerprint) }),
              date(base.observedAt) != nil, base.footprintBytes.map({ $0 >= 0 }) != false,
              document.integritySHA256 == (try checksum(document)) else { throw TaskInspectionError.invalidRecord }
    }

    private func compareSnapshots(_ before: String, _ after: String, document: inout TaskRecordDocument) throws {
        let left: SnapshotDocument, right: SnapshotDocument
        do {
            left = try normalizedSnapshot(TaskFiles.read(before), boundary: document.scope.root)
            right = try normalizedSnapshot(TaskFiles.read(after), boundary: document.scope.root)
        } catch { throw TaskInspectionError.invalidRecord }
        // Task host observations cannot establish continuity with a guest or a missing v2 environment.
        guard left.schemaVersion == 2, right.schemaVersion == 2, left.target == nil, right.target == nil,
              left.host == right.host, left.host == HostInfo.current(), left.scope == right.scope,
              left.providers.allSatisfy({ $0.environments?.isEmpty == false }),
              right.providers.allSatisfy({ $0.environments?.isEmpty == false }), snapshotPairValid(left, right, baseline: document.baseline!, current: document.current!),
              document.comparability == "comparable" else {
            document.gaps.append(.init(code: "task_snapshots_incomparable", subject: "snapshots", reason: "Snapshots require the same host, scope and complete paired v2 environments; guest or missing identities cannot establish continuity."))
            return
        }
        let diff = SnapshotDiffer.compare(before: left, after: right, beforeFile: before, afterFile: after)
        for issue in diff.incomparable {
            document.gaps.append(.init(code: "task_snapshot_" + issue.reason.rawValue, subject: issue.provider,
                reason: "The explicitly supplied package snapshots cannot be compared for this provider or environment."))
        }
        for change in diff.changes {
            let id = "snapshot:\(change.provider):\(digest(Data((change.environment ?? "unknown").utf8)).prefix(16)):\(change.name)"
            let old = change.before.isEmpty ? nil : item(id: id, category: "dependency", source: "before_snapshot", value: change.before.joined(separator: ", "))
            let new = change.after.isEmpty ? nil : item(id: id, category: "dependency", source: "after_snapshot", value: change.after.joined(separator: ", "))
            let ref = "e\(document.evidence!.count + 1)"
            document.evidence!.append(.init(id: ref, basis: "observed", source: "explicit_snapshot_pair", value: "\(change.provider) \(change.name)"))
            document.changes!.append(.init(id: id, category: "dependency", source: "explicit_snapshot_pair", before: old, after: new,
                attribution: "unattributed", evidenceRefs: [ref], suggestedAction: "Review the paired environment evidence before changing packages."))
        }
    }

    private func normalizedSnapshot(_ data: Data, boundary: String) throws -> SnapshotDocument {
        // Canonicalize only already-authorized project paths. Snapshot text never expands the read boundary.
        func normalize(_ value: String) -> String {
            var candidate = value
            #if os(macOS)
            if (candidate.hasPrefix("/tmp/") && boundary.hasPrefix("/private/tmp/")) ||
                (candidate.hasPrefix("/var/") && boundary.hasPrefix("/private/var/")) { candidate = "/private" + candidate }
            #endif
            guard candidate == URL(fileURLWithPath: candidate).standardized.path, containsPath(boundary, candidate) else { return value }
            return candidate
        }
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var providers = fields["providers"] as? [[String: Any]] else { throw TaskInspectionError.invalidRecord }
        for index in providers.indices {
            if let path = providers[index]["executablePath"] as? String { providers[index]["executablePath"] = normalize(path) }
            if var environments = providers[index]["environments"] as? [[String: Any]] {
                for position in environments.indices {
                    for key in ["rootPath", "executablePath"] {
                        if let path = environments[position][key] as? String { environments[position][key] = normalize(path) }
                    }
                }
                providers[index]["environments"] = environments
            }
            if var packages = providers[index]["packages"] as? [[String: Any]] {
                for position in packages.indices {
                    if let path = packages[position]["installPath"] as? String { packages[position]["installPath"] = normalize(path) }
                }
                providers[index]["packages"] = packages
            }
        }
        fields["providers"] = providers
        return try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func snapshotPairValid(_ before: SnapshotDocument, _ after: SnapshotDocument, baseline: TaskObservation, current: TaskObservation) -> Bool {
        guard let first = date(before.generatedAt), let last = date(after.generatedAt), first <= last,
              !before.scope.isEmpty, Set(before.scope).count == before.scope.count,
              Set(after.scope).count == after.scope.count else { return false }
        for snapshot in [before, after] {
            guard Set(snapshot.providers.map(\.id)).count == snapshot.providers.count,
                  Set(snapshot.scope) == Set(snapshot.providers.map(\.id)) else { return false }
            for provider in snapshot.providers {
                guard ["pip", "npm", "gem", "cargo", "uv_tool", "homebrew_formula", "homebrew_cask"].contains(provider.id),
                      provider.status == .ok, provider.complete, provider.error == nil,
                      let environments = provider.environments, !environments.isEmpty,
                      Set(environments.map(\.id)).count == environments.count else { return false }
                for environment in environments {
                    guard safeIdentifier(environment.id), environment.status == .ok, environment.complete, environment.error == nil,
                          let root = environment.rootPath, !root.isEmpty,
                          root == URL(fileURLWithPath: root).standardized.path,
                          let identity = baseline.environmentIdentities.first(where: { $0.path == root && $0.digest == nil }),
                          current.environmentIdentities.contains(identity),
                          !environment.executablePath.isEmpty, environment.executablePath == URL(fileURLWithPath: environment.executablePath).standardized.path, containsPath(root, environment.executablePath) else { return false }
                }
                let ids = Set(environments.map(\.id))
                var instances = Set<String>()
                for package in provider.packages {
                    guard ImpactInventory.name(package.name, provider: provider.id), ImpactInventory.version(package.version),
                          package.dependencies?.allSatisfy({ ImpactInventory.name($0, provider: provider.id) }) != false,
                          let environment = package.environmentId, ids.contains(environment),
                          let instance = package.instanceId, safeIdentifier(instance),
                          instances.insert(environment + "\n" + instance).inserted,
                          let location = package.installPath,
                          let root = environments.first(where: { $0.id == environment })?.rootPath,
                          location == URL(fileURLWithPath: location).standardized.path, containsPath(root, location) else { return false }
                }
            }
        }
        for provider in before.providers {
            guard let other = after.providers.first(where: { $0.id == provider.id }),
                  let left = provider.environments, let right = other.environments,
                  Set(left.map(\.id)) == Set(right.map(\.id)) else { return false }
            for environment in left {
                guard let match = right.first(where: { $0.id == environment.id }), environment.kind == match.kind,
                      environment.rootPath == match.rootPath, environment.executablePath == match.executablePath else { return false }
            }
        }
        return true
    }

    private func applyReceipts(_ paths: [String], expected: Set<String>, document: inout TaskRecordDocument) throws {
        for path in paths {
            let data = try TaskFiles.read(path)
            let receipt = try? JSONDecoder().decode(TaskControllerReceipt.self, from: data)
            guard let receipt, expected.contains(digest(data)), receipt.schemaVersion == 2, receipt.kind == "task_controller_receipt",
                  receipt.taskID == document.taskID, receipt.target == "host", receipt.baselineSHA256 == document.baselineSHA256,
                  receipt.result == "succeeded", let when = date(receipt.observedAt), let start = date(document.baseline!.observedAt),
                  let end = document.current.flatMap({ date($0.observedAt) }), when >= start, when <= end,
                  let index = document.changes!.firstIndex(where: { $0.id == receipt.changeID }),
                  document.changes![index].before?.fingerprint == receipt.beforeFingerprint,
                  document.changes![index].after?.fingerprint == receipt.afterFingerprint,
                  ["create", "modify", "remove", "start_service", "stop_service", "install", "uninstall"].contains(receipt.operation),
                  receiptOperationMatches(receipt.operation, change: document.changes![index]),
                  document.comparability == "comparable" else {
                document.gaps.append(.init(code: "task_receipt_unverified", subject: "receipt", reason: "The receipt lacks independently pinned bytes, a matching task/baseline/target, successful bounded operation, or exact observed transition."))
                continue
            }
            let ref = "e\(document.evidence!.count + 1)"
            document.evidence!.append(.init(id: ref, basis: "observed", source: "independently_pinned_controller_receipt",
                value: digest(data), observedAt: receipt.observedAt))
            document.changes![index].attribution = "confirmed"
            document.changes![index].evidenceRefs.append(ref)
        }
    }

    private func filePathCovered(_ path: String, observation: TaskObservation) -> Bool {
        // A skipped link or unreadable sibling does not erase the enumerated directory entries elsewhere.
        observation.fileGaps.allSatisfy { gap in
            !containsPath(gap.subject, path) && !containsPath(path, gap.subject)
        }
    }

    private func safeIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4096 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95, 58, 37, 35, 64, 43, 47].contains($0)
        }
    }

    private func receiptOperationMatches(_ operation: String, change: TaskChange) -> Bool {
        // Aggregate space groups cannot prove which individual file an operation changed.
        if change.id.hasPrefix("space:") || change.category == "process" || change.category == "environment" { return false }
        switch operation {
        case "start_service": return change.category == "service" && change.before == nil && change.after != nil
        case "stop_service": return change.category == "service" && change.before != nil && change.after == nil
        case "install": return change.id.hasPrefix("package:") && change.category == "dependency" && change.before == nil && change.after != nil
        case "uninstall": return change.id.hasPrefix("package:") && change.category == "dependency" && change.before != nil && change.after == nil
        case "create": return change.id.hasPrefix("file:") && change.before == nil && change.after != nil
        case "remove": return change.id.hasPrefix("file:") && change.before != nil && change.after == nil
        case "modify": return change.id.hasPrefix("file:") && change.before != nil && change.after != nil
        default: return false
        }
    }

    private func item(id: String, category: String, source: String, value: String) -> TaskObservationItem {
        .init(id: id, category: category, source: source, value: value, fingerprint: digest(Data((id + "\n" + source + "\n" + value).utf8)))
    }
    private func checksum(_ document: TaskRecordDocument) throws -> String {
        var copy = document; copy.integritySHA256 = nil
        return digest(try SweepPkgJSON.encode(copy))
    }
    private func independenceGap(_ root: String) -> ResourceReportGap {
        .init(code: "task_evidence_independence_unverified", subject: root,
              reason: "The caller must protect the independent baseline and independently save controller receipt SHA256 values. Filesystem location alone does not prove evidence independence or exclusive task ownership.")
    }
    private func hostIdentity() throws -> String {
        let native: Data
        #if os(Linux)
        // Boot identity comes from the kernel, never from project configuration or a hostname shared by machines.
        do { native = try ImpactFiles(root: "/proc/sys/kernel/random").read("/proc/sys/kernel/random/boot_id", maximum: 128) }
        catch { throw TaskInspectionError.targetIdentityUnavailable }
        #else
        var bytes = [UInt8](repeating: 0, count: 16)
        var timeout = timespec(tv_sec: 1, tv_nsec: 0)
        let status = bytes.withUnsafeMutableBufferPointer { gethostuuid($0.baseAddress!, &timeout) }
        guard status == 0, bytes.contains(where: { $0 != 0 }) else { throw TaskInspectionError.targetIdentityUnavailable }
        native = Data(bytes)
        #endif
        return digest(native)
    }
}

private func timestamp() -> String { SystemActivitySampling.timestamp() }
private func digest(_ data: Data) -> String { SHA256Hasher.hash(data).map { String(format: "%02x", $0) }.joined() }
private func validDigest(_ value: String) -> Bool { value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
private func date(_ string: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
}

private enum TaskFiles {
    static func read(_ path: String, maximum: Int = 8_388_608) throws -> Data {
        do { return try ImpactFiles.explicit(path, maximum: maximum) }
        catch { throw TaskInspectionError.invalidRecord }
    }
    static func validateOutput(_ output: String, scope: ResourceReportScope, project: String, worktree: String?, identities: [TaskFileIdentity] = []) throws {
        guard !output.isEmpty, !output.utf8.contains(0) else { throw TaskInspectionError.invalidOutput }
        let url = URL(fileURLWithPath: output)
        guard let parent = canonicalPath(url.deletingLastPathComponent().path),
              !containsPath(scope.root, parent), !containsPath(project, parent), worktree.map({ !containsPath($0, parent) }) != false,
              url.lastPathComponent != ".", url.lastPathComponent != ".." else { throw TaskInspectionError.invalidOutput }
        try validateAncestors(parent, protected: identities)
    }
    private static func validateAncestors(_ parent: String, protected identities: [TaskFileIdentity]) throws {
        guard !identities.isEmpty else { return }
        let descriptor = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw TaskInspectionError.invalidOutput }
        defer { close(descriptor) }
        try validateAncestors(descriptor: descriptor, protected: identities)
    }

    private static func validateAncestors(descriptor: Int32, protected identities: [TaskFileIdentity]) throws {
        var fd = dup(descriptor)
        guard fd >= 0 else { throw TaskInspectionError.invalidOutput }
        defer { close(fd) }
        for _ in 0..<1024 {
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw TaskInspectionError.invalidOutput }
            guard !identities.contains(where: { $0.device == FileIdentity(info).dev && $0.inode == FileIdentity(info).ino }) else {
                throw TaskInspectionError.invalidOutput
            }
            let ancestor = openat(fd, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard ancestor >= 0 else { throw TaskInspectionError.invalidOutput }
            var next = stat()
            guard fstat(ancestor, &next) == 0 else { close(ancestor); throw TaskInspectionError.invalidOutput }
            if next.st_dev == info.st_dev && next.st_ino == info.st_ino { close(ancestor); return }
            close(fd); fd = ancestor
        }
        throw TaskInspectionError.invalidOutput
    }

    static func write(_ document: TaskRecordDocument, output: String, scope: ResourceReportScope, project: String, worktree: String?) throws {
        try validateOutput(output, scope: scope, project: project, worktree: worktree, identities: document.baseline?.identities ?? [])
        let url = URL(fileURLWithPath: output)
        guard let parent = canonicalPath(url.deletingLastPathComponent().path) else { throw TaskInspectionError.invalidOutput }
        let directory: Int32
        do { directory = try ImpactFiles(root: parent).directory(parent) }
        catch { throw TaskInspectionError.writeFailed }
        defer { close(directory) }
        try validateAncestors(descriptor: directory, protected: document.baseline?.identities ?? [])
        let data = try SweepPkgJSON.encode(document)
        if document.kind == "task_baseline", data.count > 67_108_864 { throw TaskInspectionError.baselineTooLarge }
        let fd = openat(directory, url.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw TaskInspectionError.writeFailed }
        guard fchmod(fd, mode_t(0o600)) == 0 else { close(fd); throw TaskInspectionError.writeFailed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.synchronize(); try handle.close() }
        catch {
            // A partial file is not a valid baseline. Do not replace or retry it.
            throw TaskInspectionError.writeFailed
        }
    }
}
