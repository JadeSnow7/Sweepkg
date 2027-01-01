// Based on SwiftSweep GraphLayoutEngine / GalaxyModels at ab62275.
// Display positions are deterministic. All relationships retain their Core endpoints.
import Foundation
import SweepPkgCore

struct GalaxyLayout {
    struct Star: Identifiable {
        let node: GraphNode
        let center: CGPoint
        let radius: CGFloat
        let prominent: Bool
        var id: String { node.id }
    }

    struct Group: Identifiable {
        let cluster: GraphCluster
        let center: CGPoint
        let radius: CGFloat
        let heading: CGPoint
        var id: String { cluster.id }
    }

    struct Link: Identifiable {
        enum Kind { case dependency, duplicate, runtime }
        let id: String
        let kind: Kind
        let from: Star
        let targetID: String
        let end: CGPoint
        let inset: CGFloat
    }

    static let maxStars = 80
    static let maxGroups = 8
    static let maxLinks = 240
    let stars: [Star]
    let groups: [Group]
    let links: [Link]
    let limited: Bool

    init(graph: GraphDocument, matches: [GraphNode], selection: String?, size: CGSize) {
        // Bound only the drawing, keeping the full graph for the inspector and list.
        var buckets = Dictionary(grouping: matches, by: \.clusterId)
        var clusters = graph.clusters.filter { buckets[$0.id] != nil }.sorted {
            ($0.provider, $0.id) < ($1.provider, $1.id)
        }
        let selected = matches.first { $0.id == selection }
        if clusters.count > Self.maxGroups, let selected,
           let index = clusters.firstIndex(where: { $0.id == selected.clusterId }), index >= Self.maxGroups {
            clusters.swapAt(index, Self.maxGroups - 1)
        }
        clusters = Array(clusters.prefix(Self.maxGroups))
        // Give small clusters their exact count first, then share the remaining
        // capacity. A large first cluster must not be pruned when all stars fit.
        var limits = [String: Int]()
        var slots = Self.maxStars
        let bySize = clusters.sorted { lhs, rhs in
            (buckets[lhs.id]?.count ?? 0, lhs.id) < (buckets[rhs.id]?.count ?? 0, rhs.id)
        }
        for (index, group) in bySize.enumerated() {
            let share = slots / (bySize.count - index)
            let count = min(buckets[group.id]?.count ?? 0, share)
            limits[group.id] = count
            slots -= count
        }
        let columns = clusters.count <= 1 ? 1 : clusters.count <= 4 ? 2 : 3
        let rows = max(1, (clusters.count + columns - 1) / columns)
        let width = size.width / CGFloat(columns)
        let height = size.height / CGFloat(rows)
        let radius = max(16, min(width / 2 - 12, (height - 36) / 2))
        var stars = [Star]()
        var groups = [Group]()
        for (index, cluster) in clusters.enumerated() {
            let row = index / columns
            let count = min(columns, clusters.count - row * columns)
            let x = CGFloat(index % columns) + 0.5 + CGFloat(columns - count) / 2
            let center = CGPoint(x: x * width, y: (CGFloat(row) + 0.5) * height + 11)
            let heading = CGPoint(x: center.x, y: CGFloat(row) * height + 15)
            var members = buckets.removeValue(forKey: cluster.id) ?? []
            members.sort { lhs, rhs in
                let left = lhs.inDegree + lhs.outDegree
                let right = rhs.inDegree + rhs.outDegree
                return left == right ? lhs.id < rhs.id : left > right
            }
            let capacity = max(1, limits[cluster.id] ?? 1)
            if members.count > capacity, let i = members.firstIndex(where: { $0.id == selection }), i >= capacity {
                members.swapAt(i, capacity - 1)
            }
            let visible = members.prefix(capacity)
            let localRadius = visible.count == 1 ? min(radius, 46) : radius
            groups.append(Group(cluster: cluster, center: center, radius: localRadius, heading: heading))
            for (offset, node) in visible.enumerated() {
                var position = center
                if offset > 0 {
                    let outer = visible.count > 10
                    let angle = outer ? Double(offset) * 2.3999632297
                        : 2 * .pi * Double(offset - 1) / Double(visible.count - 1) - .pi / 2
                    let distance = outer ? 0.86 * sqrt(Double(offset) / Double(visible.count - 1)) : 0.72
                    position.x += cos(angle) * distance * radius
                    position.y += sin(angle) * distance * radius
                }
                let base = Self.starRadius(bytes: node.ownBytes)
                let cap = localRadius * 0.64 / sqrt(Double(visible.count))
                stars.append(Star(node: node, center: position, radius: max(3, min(base, cap)), prominent: offset == 0))
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: stars.map { ($0.id, $0) })
        let byGroup = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var edges = [Link]()
        for item in graph.clusterLinks {
            guard let star = byID[item.sourceNodeId], let target = byGroup[item.targetClusterId] else { continue }
            edges.append(Link(id: item.id, kind: .runtime, from: star, targetID: target.id, end: target.heading, inset: 12))
        }
        for item in graph.edges {
            guard let a = byID[item.source], let b = byID[item.target] else { continue }
            let kind: Link.Kind = item.kind == .dependsOn ? .dependency : .duplicate
            edges.append(Link(id: item.id, kind: kind, from: a, targetID: b.id, end: b.center, inset: b.radius + 2))
        }
        if edges.count > Self.maxLinks {
            edges.sort { lhs, rhs in
                let a = lhs.from.id == selection || lhs.targetID == selection || lhs.targetID == selected?.clusterId
                let b = rhs.from.id == selection || rhs.targetID == selection || rhs.targetID == selected?.clusterId
                return a == b ? lhs.id < rhs.id : a
            }
        }
        self.stars = stars
        self.groups = groups
        links = Array(edges.prefix(Self.maxLinks))
        limited = stars.count < matches.count || links.count < edges.count
    }

    static func starRadius(bytes: Int64?) -> CGFloat {
        guard let bytes, bytes > 0 else { return 8 }
        return 6 + max(0, min(1, (log10(Double(bytes)) - 3) / 6)) * 12
    }
}
