import SweepPkgCore

/// Filters match instances, leaving the observation and dependency graph intact.
public struct PackageFilter: Equatable, Sendable {
    public enum Category: CaseIterable, Sendable {
        case all, duplicates, leaves, orphans, unresolved, unknownSize, broken
    }
    public var category = Category.all
    public enum SearchMode: Sendable { case allFields, nameContains, exactName }
    public var searchMode = SearchMode.allFields
    public var nameOnly: Bool {
        get { searchMode != .allFields }
        set { searchMode = newValue ? .nameContains : .allFields }
    }
    public var cluster: String?
    public var provider: String?
    public var dependencyRoot: String?
    public var sizeOrder: SizeSortMetric? {
        didSet { if sizeOrder == nil { sizeLimit = nil } }
    }
    public var sizeLimit: Int?

    public init() {}

    public func apply(to projection: PackageProjection, query: String) -> [GraphNode] {
        let nameSearch = PackageNameFilter(query)
        let exact = searchMode == .exactName && !query.isEmpty ? PackageNameQuery(query) : nil
        let closure = dependencyRoot.map { id in
            Set(projection.transitiveDependencies(of: id).map(\.id)).union([id])
        }
        let matches = projection.report.document.nodes.filter { node in
            if let closure, !closure.contains(node.id) { return false }
            if let cluster, node.clusterId != cluster { return false }
            if let provider, node.provider != provider { return false }
            if let exact {
                guard exact.matches(node.name, provider: node.provider) else { return false }
            } else if !nameSearch.matches(node.name) {
                if nameOnly { return false }
                let fields = [node.version, node.provider, node.environmentLabel ?? "", node.environmentId ?? ""]
                guard fields.contains(where: nameSearch.matches) else { return false }
            }
            switch category {
            case .all: return true
            case .duplicates: return node.isDuplicate
            case .leaves: return node.isLeaf
            case .orphans: return node.isOrphan
            case .unresolved: return projection.observation?.graph.unresolvedDependencies(of: node.id).isEmpty == false
            case .unknownSize: return node.ownBytes == nil
            case .broken: return !projection.issues(for: node.id).isEmpty
            }
        }
        guard let sizeOrder, let sizes = projection.observation?.sizes else { return matches }
        // Preserve the CLI's ordering, ties and unknown values. Filtering happens before the limit.
        var remaining = Dictionary(uniqueKeysWithValues: matches.map { ($0.id, $0) })
        let ranking = SizeDocument(report: sizes, sort: sizeOrder, generatedAt: projection.report.document.generatedAt)
        var rows = ranking.packages.compactMap { remaining.removeValue(forKey: $0.analysisKey) }
        if !remaining.isEmpty { rows += matches.filter { remaining[$0.id] != nil } }
        return sizeLimit.map { Array(rows.prefix(max(0, $0))) } ?? rows
    }
}
