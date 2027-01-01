public struct DependencyNode: Hashable, Sendable {
    public let id: String
    public let providerID: String
    public let environmentId: String?
    public let environmentLabel: String?
    public let name: String
    public let version: String
    public let installPath: String?
    public let installedOnRequest: Bool?
    public let declaredDependencies: [String]
}

public struct RemovalImpact: Sendable, Equatable {
    public let target: DependencyNode
    public let directDependents: [DependencyNode]
    public let transitiveDependents: [DependencyNode]
    public var totalAffected: Int { transitiveDependents.count }
    let limitedEvidence: Bool
    public var isSafeToRemove: Bool { !limitedEvidence && transitiveDependents.isEmpty }
}

public struct DependencyGraph: Sendable {
    public let nodes: [DependencyNode]
    public let edgeCount: Int
    private let byID: [String: DependencyNode]
    private var forward = [String: Set<String>]()
    private var reverse = [String: Set<String>]()
    private var unresolved = [String: [String]]()
    private let localSources: Set<String>
    private(set) var localWarnings = [String]()
    // v2 snapshots describe dependencies by name only. Omit unrepresentable
    // lists so that historical graph reads cannot invent edges to other versions.
    private(set) var ambiguousSnapshotSources = Set<String>()

    private struct LookupKey: Hashable {
        let provider: String
        let environment: String?
        let name: String

        init(_ node: DependencyNode, name: String) {
            provider = node.providerID
            environment = node.environmentId
            self.name = provider == "pip" ? PackageNameNormalizer.pep503(name) : name.lowercased()
        }
    }

    public init(results: [PackageScanResult], metadata: DependencyCollectionResult) {
        localSources = Set(results.filter { $0.localDependencies != nil }.map(\.providerID))
        var byID = [String: DependencyNode]()
        for result in results {
            for package in result.packages where byID[package.analysisKey] == nil {
                let info = metadata.byInstanceId[package.analysisKey]
                byID[package.analysisKey] = DependencyNode(
                    id: package.analysisKey, providerID: package.providerID,
                    environmentId: package.environmentId, environmentLabel: package.environmentLabel,
                    name: package.name, version: package.version, installPath: package.installPath,
                    installedOnRequest: info?.installedOnRequest, declaredDependencies: info?.directDependencies ?? []
                )
            }
        }
        self.byID = byID
        nodes = byID.values.sorted { $0.id < $1.id }
        let index = Dictionary(grouping: nodes) { LookupKey($0, name: $0.name) }
        for node in nodes {
            var dependencies = Set<String>()
            for name in node.declaredDependencies {
                guard let candidates = index[LookupKey(node, name: name)] else {
                    unresolved[node.id, default: []].append(name)
                    continue
                }
                let exact = node.providerID == "pip" ? [] : candidates.filter { $0.name == name }
                if let requirement = metadata.byInstanceId[node.id]?.localRequirements?[name] {
                    // Range expressions are not proof of the installed version. Never
                    // infer an edge to all same-name versions or to a different prefix.
                    let matches = exact.filter {
                        $0.id != node.id && (requirement.isEmpty || requirement == "*" || $0.version == requirement)
                    }
                    if exact.count != 1 || matches.count != 1 { ambiguousSnapshotSources.insert(node.id) }
                    if matches.count == 1 { dependencies.insert(matches[0].id) }
                    else { unresolved[node.id, default: []].append(name) }
                    continue
                }
                for match in exact.isEmpty ? candidates : exact where match.id != node.id {
                    dependencies.insert(match.id)
                }
            }
            forward[node.id] = dependencies
            for dependency in dependencies {
                reverse[dependency, default: []].insert(node.id)
            }
        }
        edgeCount = forward.values.reduce(0) { $0 + $1.count }
        localWarnings = results.flatMap(\.localSourceWarnings)
        for provider in localSources.sorted() {
            let members = nodes.filter { $0.providerID == provider }
            let missing = members.count { metadata.byInstanceId[$0.id] == nil }
            let unknown = members.count { unresolved[$0.id] != nil }
            if missing > 0 { localWarnings.append("\(provider): \(missing) instances have no dependency declarations available.") }
            if unknown > 0 { localWarnings.append("\(provider): \(unknown) instances have unresolved dependency declarations.") }
        }
    }

    public func node(id: String) -> DependencyNode? { byID[id] }

    public func matchingNodes(named query: String) -> [DependencyNode] {
        let name = PackageNameQuery(query)
        return nodes.filter { name.matches($0.name, provider: $0.providerID) }
    }

    public func directDependencies(of nodeID: String) -> [DependencyNode] {
        ordered(forward[nodeID] ?? [])
    }

    public func transitiveDependencies(of nodeID: String) -> [DependencyNode] {
        ordered(reachable(from: [nodeID], via: forward).subtracting([nodeID]))
    }

    public func unresolvedDependencies(of nodeID: String) -> [String] {
        unresolved[nodeID] ?? []
    }

    public func directDependents(of nodeID: String) -> [DependencyNode] {
        ordered(reverse[nodeID] ?? [])
    }

    public func transitiveDependents(of nodeID: String) -> [DependencyNode] {
        ordered(reachable(from: [nodeID], via: reverse).subtracting([nodeID]))
    }

    public func removalImpact(of nodeID: String) -> RemovalImpact? {
        guard let target = byID[nodeID] else { return nil }
        return RemovalImpact(target: target, directDependents: directDependents(of: nodeID),
                             transitiveDependents: transitiveDependents(of: nodeID), limitedEvidence: localSources.contains(target.providerID))
    }

    public func leaves() -> [DependencyNode] {
        nodes.filter { reverse[$0.id] == nil }
    }

    public func exclusiveNodeIDs(for nodeID: String) -> Set<String> {
        guard byID[nodeID] != nil else { return [] }
        let closure = reachable(from: [nodeID], via: forward)
        let shared = closure.filter { id in
            reverse[id]?.contains(where: { !closure.contains($0) }) == true
        }
        // Every forward edge from the closure stays in it, including edges through cycles.
        return closure.subtracting(reachable(from: shared, via: forward))
    }

    private func ordered(_ ids: Set<String>) -> [DependencyNode] {
        ids.sorted().map { byID[$0]! }
    }

    private func reachable(from seeds: Set<String>, via edges: [String: Set<String>]) -> Set<String> {
        var visited = seeds
        var queue = Array(seeds)
        var cursor = 0
        while cursor < queue.count {
            for id in edges[queue[cursor]] ?? [] where visited.insert(id).inserted {
                queue.append(id)
            }
            cursor += 1
        }
        return visited
    }
}
