import SweepPkgCore

/// A lookup over the observed tree. Breadcrumbs never trigger a second filesystem walk.
public struct DiskProjection: Sendable {
    public struct Item: Identifiable, Sendable {
        public let node: DiskTreeNode
        public let parentID: String?
        public var id: String { node.id }
        /// The synthetic remainder borrows its parent's legacy path. Never expose it as a target.
        public var path: String? { node.isCollapsedOther == true ? nil : node.path }
        public var mayBrowse: Bool { path != nil && node.isDirectory && !node.isSymlink }
        public var children: [DiskTreeNode] { node.children ?? [] }
    }

    public let report: ResourceReport<DiskTreeDocument>
    private let index: [String: Item]

    public init(_ report: ResourceReport<DiskTreeDocument>) {
        self.report = report
        var index = [String: Item]()
        var pending = [Item(node: report.document.root, parentID: nil)]
        while let item = pending.popLast() {
            index[item.id] = item
            pending += item.children.map { Item(node: $0, parentID: item.id) }
        }
        self.index = index
    }

    public subscript(id: String) -> Item? { index[id] }

    public func breadcrumbs(to id: String) -> [Item] {
        var result = [Item]()
        var current = index[id]
        while let item = current {
            result.append(item)
            current = item.parentID.flatMap { index[$0] }
        }
        return result.reversed()
    }
}

/// Resource totals and groups can overlap via hard links. Display the original accounting.
public struct InventoryProjection: Sendable {
    public let report: ResourceReport<ProjectSpaceDocument>
    public let rows: [ProjectSpaceResource]
    private let byResource: [String: [ProjectSpaceResource]]

    public init(_ report: ResourceReport<ProjectSpaceDocument>) {
        self.report = report
        rows = report.document.resources ?? []
        byResource = Dictionary(grouping: rows, by: \.resourceID)
    }

    public var accounting: ProjectSpaceAccounting { report.document.spaceAccounting }

    /// One path can have multiple classification groups. Match exactly, never by filename.
    public func groups(for resourceID: String) -> [ProjectSpaceResource] {
        byResource[resourceID] ?? []
    }
}

public struct PlanProjection: Sendable {
    public struct Choice: Identifiable, Sendable {
        public let plan: ReclaimPlan
        public var id: String { plan.id }
        public var estimatedBytes: Int64? { plan.spaceAccounting.estimatedImmediateReclaimBytes }
        public var proposed: [ReclaimPlanItem] { plan.selected ?? [] }
        public var excluded: [ReclaimPlanItem] { plan.excluded ?? [] }

        public func decision(for resourceID: String) -> Decision? {
            if let item = proposed.first(where: { $0.resourceID == resourceID }) { return .proposed(item) }
            if let item = excluded.first(where: { $0.resourceID == resourceID }) { return .excluded(item) }
            return nil
        }
    }

    public enum Decision: Sendable {
        case proposed(ReclaimPlanItem)
        case excluded(ReclaimPlanItem)
    }

    public let report: ResourceReport<ReclaimPlanDocument>
    public let choices: [Choice]

    public init(_ report: ResourceReport<ReclaimPlanDocument>) {
        self.report = report
        choices = report.document.plans.map(Choice.init)
    }
}

/// A joint estimate cannot be reconstructed by adding overlapping individual measurements.
public struct EstimateProjection: Sendable {
    public let report: ResourceReport<ReclaimEstimateDocument>

    public init(_ report: ResourceReport<ReclaimEstimateDocument>) {
        self.report = report
    }

    public var estimatedBytes: Int64? { report.document.spaceAccounting.estimatedImmediateReclaimBytes }
    public var footprintBytes: Int64 { report.document.totalFootprintBytes }
    public var targets: [CheckpointPathMeasurement] { report.document.targets }
}

/// Store independent observations so a preview or a successful process cannot be shown as measured savings.
public struct VerificationProjection: Sendable {
    public let report: ResourceReport<ReclaimVerificationDocument>

    public init(_ report: ResourceReport<ReclaimVerificationDocument>) {
        self.report = report
    }

    public var priorEstimateBytes: Int64? { report.document.baselineSpaceAccounting?.estimatedImmediateReclaimBytes }
    public var footprintReducedBytes: Int64 { report.document.footprintReducedBytes }
    public var targetDeltas: [CheckpointPathDelta] { report.document.targetDeltas }
    public var volumeDeltas: [VolumeSpaceDelta] { report.document.volumeDeltas }
    public var integrity: ReclaimIntegrityReport { report.document.integrity }
    public var checkedProtection: Bool { integrity.checkedProtectedRootCount > 0 || integrity.checkedRepositoryCount > 0 }
    /// Broken project links are independent evidence, even if every protected item passed.
    public var affectedProjects: [AffectedProjectReport] { report.document.affectedProjects ?? [] }
    public var recommendations: [String] { report.document.recommendations }
}
