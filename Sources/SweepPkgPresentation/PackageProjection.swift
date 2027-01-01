import SweepPkgCore

/// An immutable index for both the package table and its graph. Layout, color, zoom and
/// visibility filters are intentionally absent. An installation ID is never a display name.
public struct PackageProjection: Sendable {
    public struct Neighborhood: Sendable {
        public let node: GraphNode
        public let dependencies: [GraphNode]
        public let dependents: [GraphNode]
        public let duplicates: [GraphNode]
        public let providedClusters: [GraphCluster]
        public let runtime: GraphNode?
        public let unresolved: [String]
        public let duplicateGroups: [DuplicateGroup]
    }

    public let report: ResourceReport<GraphDocument>
    public let observation: PackageObservation?
    private let nodes: [String: GraphNode]
    private let clusters: [String: GraphCluster]
    private let incoming: [String: [GraphEdge]]
    private let outgoing: [String: [GraphEdge]]
    private let runtimeLinks: [String: [GraphClusterLink]]

    public let doctor: DoctorDocument?
    public var sizesRequested: Bool { observation?.sizes != nil }
    private let duplicateGroups: [String: [DuplicateGroup]]
    private let estimatedIDs: Set<String>
    private let pathIssues: [String: [PathIssue]]

    /// Check only freshly observed paths, never paths reconstructed from an artifact.
    public init(_ observation: PackageObservation, checkPaths: Bool = false) {
        self.init(report: observation.report, observation: observation, checkPaths: checkPaths)
    }

    public init(_ report: ResourceReport<GraphDocument>) {
        self.init(report: report, observation: nil, checkPaths: false)
    }

    private init(report: ResourceReport<GraphDocument>, observation: PackageObservation?, checkPaths: Bool) {
        let health = checkPaths ? observation.map { DoctorDocument(results: $0.results, generatedAt: report.document.generatedAt) } : nil
        doctor = health
        pathIssues = Dictionary(grouping: health?.issues ?? [], by: { $0.instanceId ?? "" })
        var groups = [String: [DuplicateGroup]]()
        for group in DuplicateAnalyzer.analyze(observation?.results ?? []) {
            for id in Set(group.instances.map(\.analysisKey)) { groups[id, default: []].append(group) }
        }
        duplicateGroups = groups
        estimatedIDs = Set(report.gaps.filter { $0.code == "package_size_estimated" }.map(\.subject))
        self.observation = observation
        self.report = report
        let graph = report.document
        nodes = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
        clusters = Dictionary(uniqueKeysWithValues: graph.clusters.map { ($0.id, $0) })
        incoming = Dictionary(grouping: graph.edges, by: \.target)
        outgoing = Dictionary(grouping: graph.edges, by: \.source)
        runtimeLinks = Dictionary(grouping: graph.clusterLinks, by: \.sourceNodeId)
    }

    public func issues(for id: String) -> [PathIssue] { pathIssues[id] ?? [] }
    public func estimated(_ id: String) -> Bool { estimatedIDs.contains(id) }

    public func transitiveDependencies(of id: String) -> [GraphNode] {
        observation?.graph.transitiveDependencies(of: id).compactMap { nodes[$0.id] } ?? []
    }

    public func affected(by id: String) -> [GraphNode] {
        observation?.graph.removalImpact(of: id)?.transitiveDependents.compactMap { nodes[$0.id] } ?? []
    }

    public func neighborhood(of id: String) -> Neighborhood? {
        guard let node = nodes[id] else { return nil }
        let from = outgoing[id] ?? []
        let to = incoming[id] ?? []
        let dependencies = from.filter { $0.kind == .dependsOn }.compactMap { nodes[$0.target] }
        let dependents = to.filter { $0.kind == .dependsOn }.compactMap { nodes[$0.source] }
        let duplicates = (from + to).filter { $0.kind == .duplicateOf }.compactMap { edge in
            nodes[edge.source == id ? edge.target : edge.source]
        }.sorted { $0.id < $1.id }
        let groups = duplicateGroups[id] ?? []
        // Graph edges use an anchor to draw each group in linear space. The list
        // still needs every other member, even when the selection isn't the anchor.
        let peers = Set(groups.flatMap(\.instances).map(\.analysisKey)).subtracting([id])
        let provided = (runtimeLinks[id] ?? []).compactMap { clusters[$0.targetClusterId] }
        let runtime = clusters[node.clusterId]?.runtimeProviderNodeId.flatMap { nodes[$0] }
        return .init(node: node, dependencies: dependencies, dependents: dependents,
                     duplicates: groups.isEmpty ? duplicates : peers.sorted().compactMap { nodes[$0] },
                     providedClusters: provided, runtime: runtime,
                     unresolved: observation?.graph.unresolvedDependencies(of: id) ?? [], duplicateGroups: groups)
    }
}
