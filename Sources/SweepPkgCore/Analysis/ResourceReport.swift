import Foundation

/// Coverage describes observation quality. A complete observation can still be unsafe.
public enum ResourceCoverage: String, Encodable, Sendable {
    case complete, partial, unavailable

    init(observed: String) {
        self = Self(rawValue: observed) ?? .unavailable
    }
}

public enum ResourcePhase: String, Encodable, Sendable {
    case scan, estimate, preview, verification
}

/// Both clients consume the original typed document. Only the agent command needs this wire envelope.
public struct ResourceReport<Document: Encodable & Sendable>: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "resource_report"
    public let tool = ToolInfo()
    public let phase: ResourcePhase
    public let coverage: ResourceCoverage
    public let executionAllowed = false
    public let gaps: [ResourceReportGap]
    public let document: Document

    init(_ document: Document, phase: ResourcePhase, coverage: ResourceCoverage, gaps: [ResourceReportGap]) {
        self.document = document
        self.phase = phase
        self.coverage = coverage
        self.gaps = gaps.sorted { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
    }
}

public extension ProjectSpaceInspector {
    /// Restrict discovery to this directory, including when the caller is inside a larger project.
    func inventory(root: String) throws -> ResourceReport<ProjectSpaceDocument> {
        let document = try inspect(path: root, root: root)
        return .init(document, phase: .scan, coverage: .init(observed: document.coverage), gaps: document.gaps)
    }
}

public extension DiskTreeAnalyzer {
    func report(root: String, maxDepth: Int = 3, topChildren: Int = 12,
                minPercent: Double = 0.5) throws -> ResourceReport<DiskTreeDocument> {
        guard !root.isEmpty, !root.utf8.contains(0), maxDepth >= 0, topChildren > 0,
              (0...100).contains(minPercent) else { throw ProjectInspectionError.invalidScope }
        let document = try analyze(targetPath: root, maxDepth: maxDepth, topChildren: topChildren, minPercent: minPercent,
                                   restrictToRoot: true)
        let gaps = document.warnings.map { reason in
            let skipped = reason.hasPrefix("Nested mounted filesystem was not traversed: ")
            return ResourceReportGap(code: skipped ? "mount_skipped" : "disk_scan_incomplete",
                                     subject: document.targetPath, reason: reason)
        }
        return .init(document, phase: .scan, coverage: gaps.isEmpty ? .complete : .partial, gaps: gaps)
    }
}

public extension ReclaimPlanner {
    func preview(roots: [String], volume: String, goalBytes: Int64, protect: [String] = [],
                 preserveRecentDays: Int? = nil, pids: [Int32]? = nil) throws -> ResourceReport<ReclaimPlanDocument> {
        let document = try plan(roots: roots, volume: volume, goalBytes: goalBytes, protect: protect,
                                preserveRecentDays: preserveRecentDays, pids: pids)
        return .init(document, phase: .preview, coverage: .init(observed: document.coverage), gaps: document.gaps)
    }
}

public extension ReclaimEstimator {
    func report(paths: [String]) throws -> ResourceReport<ReclaimEstimateDocument> {
        guard !paths.isEmpty, paths.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw ProjectInspectionError.invalidScope
        }
        try Task.checkCancellation()
        let document = estimate(paths: paths)
        try Task.checkCancellation()
        let gaps = document.targets.filter { !$0.isComplete }.map {
            ResourceReportGap(code: "measurement_incomplete", subject: $0.path, reason: "The selected target could not be fully measured.")
        }
        let hasTarget = document.targets.contains(where: \.exists)
        return .init(document, phase: .estimate, coverage: !hasTarget ? .unavailable : document.isComplete ? .complete : .partial, gaps: gaps)
    }
}

public extension ReclaimVerifier {
    /// Offline verification never follows saved paths into a live scan.
    func compare(before: String, after: String) async throws -> ResourceReport<ReclaimVerificationDocument> {
        try Task.checkCancellation()
        let document = try await verify(beforeFile: before, afterFile: after)
        return try verificationReport(document)
    }

    /// In-memory variant for clients that do not persist scan history.
    func compare(before: ReclaimCheckpointDocument, after: ReclaimCheckpointDocument) async throws -> ResourceReport<ReclaimVerificationDocument> {
        try Task.checkCancellation()
        let document = try await compareEvidence(before, after)
        return try verificationReport(document)
    }

    private func verificationReport(_ document: ReclaimVerificationDocument) throws -> ResourceReport<ReclaimVerificationDocument> {
        try Task.checkCancellation()
        // A verified mismatch or delayed space recovery is a finding, not missing evidence.
        // Keep the full warnings and the independent integrity result in the document.
        let gaps: [ResourceReportGap] = document.isComplete ? [] : [
            .init(code: "verification_incomplete", subject: document.beforeFile, reason: "Checkpoint evidence is incomplete. Inspect the verification and integrity warnings.")
        ]
        return .init(document, phase: .verification, coverage: document.isComplete ? .complete : .partial, gaps: gaps)
    }
}
