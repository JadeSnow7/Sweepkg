public struct DepsSummary: Encodable, Equatable, Sendable {
    public let totalPackages: Int
    public let totalEdges: Int
    public let leafCount: Int
}

/// Impact of one observed installation. These identifiers describe references,
/// never a command, executable, approval or proof of safe removal.
public struct PackageRemovalPreview: Encodable, Equatable, Sendable {
    public let instanceID: String
    public let dependentInstanceIDs: [String]
    public let runtimeClusterIDs: [String]
    public let sameEnvironmentPeers: [String]
    public let limitedEvidence: Bool
    public let executionAllowed = false
}

public extension PackageObservation {
    func removalPreview(of id: String) -> PackageRemovalPreview? {
        guard let impact = graph.removalImpact(of: id) else { return nil }
        let item = impact.target
        let peers = graph.matchingNodes(named: item.name).filter {
            $0.providerID == item.providerID && $0.environmentId == item.environmentId && $0.id != id
        }.map(\.id)
        let runtime = report.document.clusterLinks.filter { $0.sourceNodeId == id }.map(\.targetClusterId).sorted()
        return PackageRemovalPreview(instanceID: id, dependentInstanceIDs: impact.transitiveDependents.map(\.id),
                                     runtimeClusterIDs: runtime, sameEnvironmentPeers: peers,
                                     limitedEvidence: impact.limitedEvidence || report.coverage != .complete)
    }
}

public struct DepsMatchRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let instanceId: String
    public let installedOnRequest: Bool?
    public let directDependencies: [String]
    public let transitiveDependencies: [String]
    public let unresolvedDependencies: [String]
    public let directDependents: [String]
    public let directDependentCount: Int
    public let transitiveDependents: [String]
    public let transitiveDependentCount: Int
    public let isSafeToRemove: Bool
    public let removalPreview: PackageRemovalPreview?
}

public struct DepsLeafRecord: Encodable, Equatable, Sendable {
    public let provider: String
    public let environment: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let instanceId: String
    public let installedOnRequest: Bool?
    public let directDependencies: [String]
}

public struct DepsDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "deps"
    public let generatedAt: String
    public let tool: ToolInfo
    public let query: String?
    public let summary: DepsSummary
    public let warnings: [String]
    public let matches: [DepsMatchRecord]?
    public let leaves: [DepsLeafRecord]?

    public init(
        graph: DependencyGraph, query: String? = nil, warnings: [String] = [],
        generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo()
    ) {
        self.init(graph: graph, query: query, warnings: warnings, generatedAt: generatedAt, tool: tool, observation: nil)
    }

    public init(observation: PackageObservation, query: String?) {
        self.init(graph: observation.graph, query: query, warnings: observation.metadata.warnings,
                  generatedAt: observation.report.document.generatedAt, tool: ToolInfo(), observation: observation)
    }

    private init(graph: DependencyGraph, query: String?, warnings: [String], generatedAt: String,
                 tool: ToolInfo, observation: PackageObservation?) {
        self.generatedAt = generatedAt
        self.tool = tool
        self.query = query
        self.warnings = warnings + graph.localWarnings
        let leafNodes = graph.leaves()
        summary = DepsSummary(totalPackages: graph.nodes.count, totalEdges: graph.edgeCount, leafCount: leafNodes.count)

        func names(_ nodes: [DependencyNode]) -> [String] {
            Set(nodes.map(\.name)).sorted()
        }
        if let query {
            matches = graph.matchingNodes(named: query).map { node in
                let direct = names(graph.directDependents(of: node.id))
                let transitive = names(graph.transitiveDependents(of: node.id))
                let review = observation?.removalPreview(of: node.id)
                let additionalRisks = review.map { $0.limitedEvidence || !$0.runtimeClusterIDs.isEmpty || !$0.sameEnvironmentPeers.isEmpty } ?? false
                return DepsMatchRecord(
                    provider: node.providerID, environment: node.environmentId, environmentLabel: node.environmentLabel,
                    name: node.name, version: node.version, instanceId: node.id, installedOnRequest: node.installedOnRequest,
                    directDependencies: names(graph.directDependencies(of: node.id)),
                    transitiveDependencies: names(graph.transitiveDependencies(of: node.id)),
                    unresolvedDependencies: graph.unresolvedDependencies(of: node.id),
                    directDependents: direct, directDependentCount: direct.count,
                    transitiveDependents: transitive, transitiveDependentCount: transitive.count,
                    isSafeToRemove: !additionalRisks && (graph.removalImpact(of: node.id)?.isSafeToRemove == true), removalPreview: review
                )
            }
            leaves = nil
        } else {
            matches = nil
            leaves = leafNodes.map { node in
                DepsLeafRecord(
                    provider: node.providerID, environment: node.environmentId, environmentLabel: node.environmentLabel,
                    name: node.name, version: node.version, instanceId: node.id, installedOnRequest: node.installedOnRequest,
                    directDependencies: names(graph.directDependencies(of: node.id))
                )
            }
        }
    }
}
